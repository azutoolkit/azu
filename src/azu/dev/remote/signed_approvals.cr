require "base64"
require "digest/sha256"
require "json"
require "../../clock"
require "./approvals"
require "./ssh_signature"

module Azu
  module Dev
    module Remote
      # Approvals signed with SSH keys. The people are listed in the app; no server is asked.
      #
      # ```
      # config.remote_dashboard.signed do |people|
      #   people.asker "ana", "ssh-ed25519 AAAA..."
      #   people.approver "sam", "sk-ssh-ed25519@openssh.com AAAA..."
      # end
      # ```
      #
      # A token has two documents, each with its signature: the `Approval`, signed by the approver, and the `SessionKey`, with
      # which the person it was given to says which key signs the requests. Neither is a secret: without the person's SSH key
      # an approval is worth nothing.
      #
      # An app that others install takes the list from the environment instead (`from_env`).
      #
      # With `people.without_approval = true` and no approver, a person on the list comes in alone: they sign an `Entry` in
      # place of the two documents. `REMOTE_DASHBOARD_PEOPLE` is that list in the environment.
      #
      # In edit mode (`REMOTE_DASHBOARD_EDIT`) each change is signed too: by the approver, or on a list without one by the person.
      #
      # Whoever can change and deploy the list can let themselves in: guard the file with a required review.
      class SignedApprovals < Approvals
        PEOPLE    = "REMOTE_DASHBOARD_PEOPLE"
        ASKERS    = "REMOTE_DASHBOARD_ASKERS"
        APPROVERS = "REMOTE_DASHBOARD_APPROVERS"
        TOUCH     = "REMOTE_DASHBOARD_REQUIRE_TOUCH"
        # `ana ssh-ed25519 AAAA... ana@laptop`
        ENTRY = /\A(\S.*?)\s+((?:sk-)?ssh-\S+\s+\S.*)\z/

        # How long the answer of `revoked` is believed.
        TRUSTED_FOR = 15.seconds
        # How far the clocks may be apart.
        SKEW = 30.seconds
        # How long after the question it may be answered.
        ANSWERED_WITHIN = 4.hours
        MAX_REASON      = 300
        # The longest somebody may be in edit mode.
        EDIT_MINUTES = 30
        # Approvals taken back that are remembered.
        KEPT = 1000

        # What an approver signs (`azu approve`). Times are Unix seconds. A field nobody here knows makes it worthless: it may
        # say something that matters.
        struct Approval
          include JSON::Serializable
          include JSON::Serializable::Strict

          NAMESPACE = "azu-dashboard-approval"

          getter v : Int32
          getter url : String
          # The name and the fingerprint of the key of whoever asked.
          getter person : String
          getter key : String
          getter scope : String
          getter reason : String
          getter ticket : String?
          getter minutes : Int32
          getter asked_at : Int64
          getter approver : String
          getter approved_at : Int64
          getter ends_at : Int64
        end

        # What the person signs when they connect (`azu connect --dashboard`).
        struct SessionKey
          include JSON::Serializable
          include JSON::Serializable::Strict

          NAMESPACE = "azu-dashboard-session"

          getter v : Int32
          getter url : String
          # The SHA-256 of the approval, in hexadecimal.
          getter approval : String
          # The thumbprint of the session's key.
          getter jkt : String
        end

        # What a person signs to come in where nobody has to approve (`azu connect`).
        struct Entry
          include JSON::Serializable
          include JSON::Serializable::Strict

          NAMESPACE = "azu-dashboard-entry"

          getter v : Int32
          getter url : String
          # What it is for, in version 2.
          getter scope : String?
          getter reason : String
          getter ticket : String?
          getter minutes : Int32
          getter entered_at : Int64
          getter ends_at : Int64
          # The thumbprint of the session's key.
          getter jkt : String
        end

        # What an approver signs to take an approval back (`azu approve --revoke`).
        struct Revocation
          include JSON::Serializable
          include JSON::Serializable::Strict

          NAMESPACE = "azu-dashboard-revocation"

          getter v : Int32
          getter url : String
          getter approval : String
        end

        # Somebody's key.
        record Owner, name : String, key : SSHKey

        # Whoever is on the list comes in alone. It needs a list without approvers, so that nobody thinks they are asked.
        property? without_approval : Bool = false
        # The key that decides (the approver's, or without approval the person's) must be on a hardware token, and touched each time.
        property? require_touch : Bool = false
        # The longest an approval may be.
        property max_minutes : Int32 = 240

        # Whether the approval with this id was taken back, for an app that keeps that where every instance sees it. Without
        # it an instance knows only what it was told itself, until it is restarted.
        setter revoked : Proc(String, Bool)?

        @askers = [] of Owner
        @approvers = [] of Owner
        # By approver, so that one of them (or whoever has their key) cannot use up the room of the others.
        @taken_back = {} of String => Hash(String, Time)
        @answers = {} of String => {Bool, Time::Instant}
        @lock = Mutex.new
        @unreadable : String?

        def initialize(@settings : Configuration)
        end

        # The people of `REMOTE_DASHBOARD_PEOPLE`, or of `REMOTE_DASHBOARD_ASKERS`, and of `REMOTE_DASHBOARD_APPROVERS`; nil when
        # none is set. `PEOPLE` without `APPROVERS` is the only way to a list without approval: `ASKERS` alone is one that was
        # not finished. An entry is a name and the line of a `.pub` file; entries are on lines of their own or separated by `;`.
        # What cannot be read is the `problem`: it stops the boot of a process whose dashboard is on, and no other.
        def self.from_env(settings : Configuration) : SignedApprovals?
          return unless {PEOPLE, ASKERS, APPROVERS}.any? { |name| ENV[name]?.presence }
          new(settings).tap(&.read_env)
        end

        protected def read_env : Nil
          return @unreadable = "REMOTE_DASHBOARD_ISSUER and #{PEOPLE}, #{ASKERS} or #{APPROVERS} are set: keep the server or the list" if ENV["REMOTE_DASHBOARD_ISSUER"]?.presence
          people = ENV[PEOPLE]?.presence
          return @unreadable = "#{PEOPLE} and #{ASKERS} are set: keep one list" if people && ENV[ASKERS]?.presence
          @without_approval = !people.nil? && ENV[APPROVERS]?.presence.nil?
          entries(PEOPLE) { |name, key| asker(name, key) }
          entries(ASKERS) { |name, key| asker(name, key) }
          entries(APPROVERS) { |name, key| approver(name, key) }
          case ENV[TOUCH]?.presence
          when "true"       then @require_touch = true
          when nil, "false" then @require_touch = false
          else                   raise ArgumentError.new("#{TOUCH} must be true or false")
          end
        rescue ex : ArgumentError
          @unreadable = ex.message
        end

        # An entry that is no entry is not repeated: it may be a private key that somebody pasted. Quotes around the whole list are
        # those of a `.env` line, which some hosts keep.
        private def entries(variable : String, & : String, String ->) : Nil
          ENV.fetch(variable, "").strip.gsub(/\A"(.*)"\z/m, "\\1").split(/[;\n]/, remove_empty: true).map(&.strip).reject(&.empty?).each_with_index(1) do |entry, number|
            match = ENTRY.match(entry) || raise ArgumentError.new("#{variable}: entry #{number} is not `name ssh-ed25519 AAAA...`")
            begin
              yield match[1], match[2]
            rescue ex : ArgumentError
              raise ArgumentError.new("#{variable}: #{ex.message}")
            end
          end
        end

        # *name* may ask, with the key of this line of a `.pub` file. Say it again for another key. Raises `ArgumentError`.
        def asker(name : String, key : String) : Nil
          add(@askers, name, key)
        end

        # *name* may approve what others ask. Raises `ArgumentError`.
        def approver(name : String, key : String) : Nil
          add(@approvers, name, key)
        end

        def revoked(&block : String -> Bool) : Nil
          @revoked = block
        end

        def kind : String
          alone? ? "none" : "signed"
        end

        # A client that does not know `Entry` cannot come in.
        def version : Int32
          alone? ? 2 : 1
        end

        def hints : Hash(String, String)
          {"max_minutes" => @max_minutes.to_s, "edit_minutes" => {EDIT_MINUTES, @max_minutes}.min.to_s, "touch" => @require_touch.to_s}
        end

        def problem : String?
          @unreadable || gap || touch_problem
        end

        # Who is missing on the list, or there twice.
        private def gap : String?
          return "nobody may ask: `people.asker \"ana\", \"ssh-ed25519 ...\"`, or #{without_approval? ? PEOPLE : ASKERS}" if @askers.empty?
          if owner = shared_key
            return "#{owner.name} has a key that is also listed under another name: it would not say who they are"
          end
          without_approval? ? contradiction : approver_gap
        end

        private def contradiction : String?
          "`without_approval` is on, and #{@approvers.first.name} is an approver: keep one of them" unless @approvers.empty?
        end

        private def approver_gap : String?
          return "nobody may approve: `people.approver \"sam\", \"ssh-ed25519 ...\"`, or #{APPROVERS}" if @approvers.empty?
          alone = @askers.find { |asker| @approvers.all? { |approver| approver.name == asker.name } }
          "nobody else can approve what #{alone.name} asks" if alone
        end

        private def touch_problem : String?
          return unless require_touch?
          soft = (without_approval? ? @askers : @approvers).find { |owner| !owner.key.hardware? } || return
          "require_touch is on, and #{soft.name} would #{without_approval? ? "come in" : "approve"} with a key that is not on a hardware token"
        end

        private def alone? : Bool
          without_approval? && @approvers.empty?
        end

        def grant(token : String) : Grant?
          alone? ? entered(token) : approved(token)
        rescue JSON::ParseException | ArgumentError | OverflowError
          nil
        end

        # The person's own word, on a list without approvers. The records have them as their own approver, which azu accepts in
        # no other case: nobody else agreed.
        private def entered(token : String) : Grant?
          parts = token.split('.')
          return unless parts.size == 2
          text = decode(parts[0])
          person = signer(@askers, parts[1], text, Entry::NAMESPACE, touch: require_touch?) || return
          entry = Entry.from_json(text)
          scopes = scopes(entry) || return
          return unless entry.url == @settings.url && lasts?(entry, entry.entered_at)
          id = Digest::SHA256.hexdigest(text)
          return if revoked?(id)
          Grant.new(token, person.name, person.name, scopes, Time.unix(entry.ends_at), entry.jkt, details(entry, id, person, person))
        end

        # Version 1 is for looking and says nothing of it, version 2 names what it is for. An app from before edit mode refuses the
        # second, whose field it does not know.
        private def scopes(entry : Entry) : Array(String)?
          scope = entry.scope
          case entry.v
          when 1 then [Grant::OBSERVE] unless scope
          when 2 then [Grant::OBSERVE, Grant::EDIT] if scope == "#{Grant::OBSERVE} #{Grant::EDIT}"
          end
        end

        private def approved(token : String) : Grant?
          approval_text, approval_signature, session_text, session_signature = documents(token) || return
          approver = signer(@approvers, approval_signature, approval_text, Approval::NAMESPACE, touch: require_touch?) || return
          person = signer(@askers, session_signature, session_text, SessionKey::NAMESPACE) || return
          approval = Approval.from_json(approval_text)
          id = Digest::SHA256.hexdigest(approval_text)
          session = SessionKey.from_json(session_text)
          return unless between?(approval, person, approver) && now?(approval) && opens?(session, id)
          return if revoked?(id)
          Grant.new(token, person.name, person.name, approval.scope.split, Time.unix(approval.ends_at), session.jkt, details(approval, id, approver, person))
        end

        def edits? : Bool
          true
        end

        # Where nobody has to approve, the person signs what they asked for, else an approver who is not that person.
        def signer_of(document : String, signature : String, grant : Grant) : Signer?
          owner = signer(alone? ? @askers : @approvers, signature.strip, document, Change::NAMESPACE, touch: require_touch?) || return
          Signer.new(owner.name, owner.key.fingerprint) if (owner.name == grant.subject) == alone?
        rescue ArgumentError
          nil
        end

        def revoke(text : String) : String?
          parts = text.strip.split('.')
          return unless parts.size == 2
          document = decode(parts[0])
          approver = signer(@approvers, parts[1], document, Revocation::NAMESPACE, touch: require_touch?) || return
          revocation = Revocation.from_json(document)
          return unless revocation.v == 1 && revocation.url == @settings.url && revocation.approval.matches?(/\A[0-9a-f]{64}\z/)
          @lock.synchronize do
            now = Clock.now
            own = @taken_back[approver.name] ||= {} of String => Time
            own.reject! { |_, forget_at| forget_at < now }
            own.shift if own.size >= KEPT
            own[revocation.approval] = now + @max_minutes.minutes + SKEW # it is over by then
          end
          approver.name
        rescue JSON::ParseException | ArgumentError
          nil
        end

        def forget : Nil
          @lock.synchronize { @answers.clear }
        end

        private def add(list : Array(Owner), name : String, key : String) : Nil
          raise ArgumentError.new("A name is needed for #{key}") if name.blank?
          list << Owner.new(name, SSHKey.parse(key))
        rescue ex : ArgumentError
          raise ArgumentError.new("The key of #{name.inspect}: #{ex.message}")
        end

        private def shared_key : Owner?
          all = @askers + @approvers
          all.find { |owner| all.any? { |other| other.key == owner.key && other.name != owner.name } }
        end

        # Whose signature it is, when it is good and by somebody on the list.
        private def signer(list : Array(Owner), signature : String, document : String, namespace : String, touch : Bool = false) : Owner?
          made = SSHSignature.new(bytes(signature))
          # the listed key, whose half in OpenSSL is there already
          owner = list.find { |listed| listed.key == made.key } || return
          owner if made.signs?(document, namespace, owner.key) && (!touch || made.touched?)
        end

        # The approval, its signature, the session's key and its signature.
        private def documents(token : String) : {String, String, String, String}?
          parts = token.split('.')
          {decode(parts[0]), parts[1], decode(parts[2]), parts[3]} if parts.size == 4
        end

        private def opens?(session : SessionKey, approval : String) : Bool
          session.v == 1 && session.url == @settings.url && session.approval == approval
        end

        # Whether the approval names both of them, and they are two people.
        private def between?(approval : Approval, person : Owner, approver : Owner) : Bool
          approval.v == 1 && approval.url == @settings.url &&
            approval.person == person.name && approval.key == person.key.fingerprint &&
            approval.approver == approver.name && approver.name != person.name
        end

        # Whether it is good at this moment, and was given within the rules.
        private def now?(approval : Approval) : Bool
          asked, approved = Time.unix(approval.asked_at), Time.unix(approval.approved_at)
          asked <= approved + SKEW && approved - asked <= ANSWERED_WITHIN && lasts?(approval, approval.approved_at)
        end

        # Whether what was signed at *from* is good now, is not longer than it may be, and says why in words a log can hold.
        private def lasts?(signed : Approval | Entry, from : Int64) : Bool
          now, start, ends = Clock.now, Time.unix(from), Time.unix(signed.ends_at)
          return false unless start <= now + SKEW && now < ends
          most = signed.scope.try(&.split.includes?(Grant::EDIT)) ? {EDIT_MINUTES, @max_minutes}.min : @max_minutes
          return false unless 0 < signed.minutes <= most && ends - start <= signed.minutes.minutes
          !signed.reason.blank? && {signed.reason, signed.ticket || ""}.all? { |text| text.size <= MAX_REASON && text.each_char.none?(&.control?) }
        end

        private def revoked?(id : String) : Bool
          @lock.synchronize { return true if @taken_back.any? { |_, own| own.has_key?(id) } }
          ask = @revoked || return false
          now = Clock.instant
          kept = @lock.synchronize { @answers[id]? }
          return kept[0] if kept && now - kept[1] < TRUSTED_FOR
          answer = begin
            ask.call(id)
          rescue ex
            raise Unavailable.new("Whether approval #{id[0, 16]} was taken back could not be asked (#{ex.class.name})", cause: ex)
          end
          @lock.synchronize do
            @answers.shift if @answers.size >= KEPT
            @answers[id] = {answer, now}
          end
          answer
        end

        private def details(signed : Approval | Entry, id : String, approver : Owner, person : Owner) : Hash(String, String)
          details = {"approval" => id, "approver" => approver.name, "approver_key" => approver.key.fingerprint,
                     "person_key" => person.key.fingerprint, "reason" => signed.reason}
          signed.ticket.try { |ticket| details["ticket"] = ticket }
          details
        end

        private def decode(text : String) : String
          String.new(bytes(text)).tap { |decoded| raise ArgumentError.new("not text") unless decoded.valid_encoding? }
        end

        private def bytes(text : String) : Bytes
          raise ArgumentError.new("not base64url") unless text.matches?(/\A[A-Za-z0-9_-]+\z/)
          Base64.decode(text)
        rescue Base64::Error
          raise ArgumentError.new("not base64url")
        end
      end
    end
  end
end
