require "digest/sha256"
require "../../auth/principal"
require "../observation"
require "../remote_view"
require "./grant"

module Azu
  module Dev
    module Remote
      # The app's audit callback could not write that somebody looks, so nobody does.
      class Unrecorded < Exception
      end

      # As many people as allowed look at this instance, or somebody else is in edit mode.
      class Busy < Exception
      end

      # One person looking at this instance, from their `POST /session` until they leave, the approval ends or is taken back,
      # or nothing was asked for a while.
      class Session
        getter id : String = Random::Secure.hex(8)
        getter digest : String
        getter grant : Grant
        getter started : Time::Instant = Clock.instant
        property seen : Time::Instant = Clock.instant
        property page : {String, Time::Instant}?

        def initialize(@grant : Grant)
          @digest = Digest::SHA256.hexdigest(@grant.token)
        end

        def over?(idle : Time::Span) : String?
          return "expired" if Clock.now >= @grant.ends_at
          "idle" if Clock.instant - @seen >= idle
        end
      end

      # The sessions of one app. What is collected for them starts with the first and is forgotten with the last. Start and
      # end are written with `config.on_audit`, the start before anything is shown.
      class Sessions
        @open = [] of Session
        @lock = Mutex.new

        def initialize(@config : Azu::Configuration)
        end

        private def settings : Configuration
          @config.remote_dashboard
        end

        def size : Int32
          @lock.synchronize { @open.size }
        end

        def find(grant : Grant) : Session?
          digest = Digest::SHA256.hexdigest(grant.token)
          @lock.synchronize do
            @open.find { |session| session.digest == digest }.try { |session| session if session.over?(settings.idle).nil? }
          end
        end

        # Whether nobody ended *session* and its time is not over.
        def open?(session : Session) : Bool
          @lock.synchronize { @open.includes?(session) && session.over?(settings.idle).nil? }
        end

        # A person has one session here: another token of theirs takes the place of the earlier.
        def open(grant : Grant, client : String?) : Session
          sweep
          session = Session.new(grant)
          @lock.synchronize do
            if same = @open.find { |other| other.digest == session.digest }
              return same
            end
            earlier = @open.find { |other| other.grant.subject == grant.subject }
            raise Busy.new("#{settings.max_sessions} people look at this instance already") if earlier.nil? && @open.size >= settings.max_sessions
            if grant.edit? && (editor = @open.find { |other| other.grant.edit? && other != earlier })
              raise Busy.new("#{editor.grant.person} is in edit mode on this instance")
            end
            begin
              record("dashboard.session_start", session, Instrumentation::AuditOutcome::Succeeded, client)
            rescue ex
              raise Unrecorded.new("The audit callback raised #{ex.class.name}", cause: ex)
            end
            Azu.with_config(@config) { Observation.watch(settings.call_sites?) }
            earlier.try { |other| close(other, "replaced") }
            @open << session
          end
          session
        end

        def end(session : Session, reason : String) : Nil
          @lock.synchronize { close(session, reason) }
        end

        # Ends the session of a token that is no longer good.
        def revoke(token : String) : Nil
          digest = Digest::SHA256.hexdigest(token)
          @lock.synchronize { @open.find { |session| session.digest == digest }.try { |session| close(session, session.over?(settings.idle) || "revoked") } }
        end

        # Ends the sessions whose approval no longer stands.
        def recheck(& : Grant -> Bool) : Nil
          over = @lock.synchronize { @open.dup }.reject { |session| yield session.grant }
          over.each { |session| self.end(session, "revoked") }
        end

        def sweep : Nil
          @lock.synchronize do
            @open.dup.each { |session| session.over?(settings.idle).try { |reason| close(session, reason) } }
          end
        end

        def end_all(reason : String) : Nil
          @lock.synchronize { @open.dup.each { |session| close(session, reason) } }
        end

        private def close(session : Session, reason : String) : Nil
          return unless @open.delete(session)
          Azu.with_config(@config) { Observation.unwatch }
          record("dashboard.session_end", session, Instrumentation::AuditOutcome::Succeeded, nil, reason)
        rescue ex
          LOG.error { "The end of dashboard session #{session.id} could not be written to the audit log (#{ex.class.name})" }
        end

        # Writes down a change of *session*, before it is made and when it ended. Raises `Unrecorded`.
        def record_change(session : Session, action : String, outcome : Instrumentation::AuditOutcome, code : String?, details : Hash(String, String)) : Nil
          record(action, session, outcome, nil, code, details)
        rescue ex
          raise Unrecorded.new("The audit callback raised #{ex.class.name}", cause: ex)
        end

        # On the program's first thread, where the app's callback runs for every other event too.
        private def record(action : String, session : Session, outcome : Instrumentation::AuditOutcome, client : String?, reason : String? = nil,
                           more = {} of String => String) : Nil
          grant = session.grant
          event = Instrumentation::AuditEvent.new(action, reason && more.empty? ? "DELETE" : "POST", nil, more.empty? ? "/session" : "/changes", identity(grant), 200, outcome,
            reason, Clock.instant - session.started, session.id, client, grant.details.merge(more))
          told = {session: session.id, person: grant.subject, scope: grant.scopes.join(' '), ends_at: grant.ends_at.to_rfc3339, reason: reason}
          if more.empty?
            LOG.info &.emit(action, told)
          else
            LOG.info &.emit(action, told.merge({change: more["change"]?, kind: more["kind"]?, what: more["what"]?, signed_by: more["signed_by"]?}))
          end
          Remote.on_first_thread { @config.emit_audit!(event) }
        end

        private def identity(grant : Grant) : Auth::Identity
          Auth::Identity.new(grant.subject, grant.person, [] of String, grant.scopes, auth_scheme: :dpop)
        end
      end
    end
  end
end
