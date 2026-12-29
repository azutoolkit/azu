require "./received_body"

module Azu
  module CQL
    # A plain `HTTP::Handler` for the chain of an app (`app.server([...])`, `app.default_handlers`):
    # it opens the request's `RequestContext` (so every SQL statement and transaction is tagged with
    # the request in `QueryStore`) and, with `transaction: true`, runs the rest of the chain in a CQL
    # transaction on one connection.
    #
    #   app.server(app.default_handlers + [Azu::CQL::Middleware.new(AppDB, transaction: true)] of HTTP::Handler)
    #
    # The transaction commits when the response status is below `rollback_from` (400 by default) and
    # rolls back on an exception (which keeps propagating, so put the handler *after* `Rescuer`, which
    # renders it) or a status of `rollback_from` and above. The request's body is read before the
    # transaction opens (see `ReceivedBody`), so a client that is slow to send it holds no connection.
    # Transactions are per fiber, so requests served concurrently never share one. Without `transaction`
    # CQL checks out a pooled connection per statement, as usual.
    #
    # CQL's exceptions that escape are the client's to correct, so they are not a 500: a failed model
    # validation becomes `Response::ValidationError` (422), a record that was not found (`find!`)
    # `Response::NotFound` (404), and a value a unique index already holds `Response::Conflict` (409).
    #
    # With `query_cache: true` the request also runs in CQL's request query cache (`::CQL.with_request_cache`) under
    # its request id, and `Azu::CQL.request_cache_stats` reports its repeated queries. It needs CQL's cache on
    # (`config.cache.on`) and CQL's per-fiber request tracker (tested with CQL 0.0.925 or newer).
    # Older process-wide trackers are refused at construction when this option is enabled.
    class Middleware
      include HTTP::Handler

      private LOG = ::Log.for("azu.cql")

      getter? transaction : Bool
      getter rollback_from : Int32
      getter? query_cache : Bool

      # `schema` is resolved on first use when given as a block (`Middleware.new(transaction: true) { AppDB }`),
      # since initializers run before `db/schema.cr`.
      def initialize(@schema : ::CQL::Schema, @transaction : Bool = false, @rollback_from : Int32 = 400, @query_cache : Bool = false)
        RequestCache.ensure_supported! if @query_cache
        @provider = nil
      end

      def initialize(@transaction : Bool = false, @rollback_from : Int32 = 400, @query_cache : Bool = false, &@provider : -> ::CQL::Schema)
        RequestCache.ensure_supported! if @query_cache
        @schema = nil
      end

      # Raised inside the transaction to roll it back for a status, and caught right outside it: CQL logs
      # a warning for every `DB::Rollback`, which would flood the log with one line per 4xx.
      private class StatusRollback < Exception
        include Instrumentor::IntentionalRollback # a rolled back transaction, not an error, in the dashboard
      end

      def call(context : HTTP::Server::Context) : Nil
        RequestContext.scope(context) do |info|
          within_query_cache(info) { @transaction ? receive_then_transact(context) : call_next(context) }
        rescue error : ::CQL::RecordInvalid
          raise CQL.unprocessable(error)
        rescue error : ::CQL::ValidationError
          raise CQL.unprocessable(error)
        rescue error : ::CQL::ActiveRecord::Validations::ValidationError
          raise CQL.unprocessable(error)
        rescue error : DB::NoResultsError | ::CQL::RecordNotFound
          log_answer(404, error)
          raise Response::NotFound.new(context.request.path)
        rescue error : ::CQL::RecordNotUnique
          log_answer(409, error)
          raise Response::Conflict.new("A record with the same value already exists.")
        end
      end

      # Outside the transaction, so the tracker also ends when the transaction rolls back or the commit fails.
      private def within_query_cache(info : RequestContext::Info, &) : Nil
        return yield unless @query_cache
        RequestCache.scope(info.request_id) { yield }
      end

      # Also what a missing row of an association, or a duplicate the app made itself, looks like: it leaves a line. The
      # error's text can hold a value of the record, so it goes to the debug level with the backtrace.
      private def log_answer(status : Int32, error : Exception) : Nil
        LOG.info { "answered #{status} for #{error.class}; the debug level has the backtrace" }
        LOG.debug(exception: error) { "answered #{status}" }
      end

      private def receive_then_transact(context : HTTP::Server::Context) : Nil
        body = context.request.body
        return within_transaction(context) unless body

        ReceivedBody.read(body) do |received|
          context.request.body = received
          within_transaction(context)
        end
      ensure
        context.request.body = body # the received one ends with its temp file
      end

      private def within_transaction(context : HTTP::Server::Context) : Nil
        handled = false
        begin
          schema.transaction do |_tx|
            call_next(context)
            handled = true
            raise StatusRollback.new if context.response.status_code >= @rollback_from
          end
        rescue StatusRollback
        rescue error
          discard_success(context) if handled # the commit failed: the buffered success must not precede the error page
          raise error
        end
      end

      private def discard_success(context : HTTP::Server::Context) : Nil
        return if context.response.wrote_headers?
        context.response.reset
        HeadOutput.wrap(context, force: true) # reset puts back the original output, which would send a HEAD's error page
      end

      private def schema : ::CQL::Schema
        @schema ||= (@provider || raise ArgumentError.new("Azu::CQL::Middleware needs a schema")).call
      end
    end
  end
end
