module Azu
  module Contract
    # A contract that did not hold: a bug in the program, not in the request, so it answers 500
    # (`code: "contract_violated"`, `detail` naming the contract).
    #
    # `counterexample` holds the arguments, the instance variables and the `old:` snapshot the contract saw, each
    # as `inspect` with `[FILTERED]` for what has a secret-looking name, and the request without its headers, query and
    # body (`Shown`). It is written to the log, and it is the error's `details` in development only (the `Envelope` format
    # prints them): the body sent elsewhere names the contract and nothing else.
    class Violation < Response::Error
      getter contract : String
      getter counterexample : Hash(String, String)

      def initialize(@contract : String, @counterexample : Hash(String, String))
        super(
          title: "Contract violated",
          status: HTTP::Status::INTERNAL_SERVER_ERROR,
          code: "contract_violated",
          detail: "#{@contract} did not hold",
        )
        self.details = JSON.parse(@counterexample.to_json) if Azu.current_config.env.development?
      end

      protected def withhold : Nil
        super
        self.details = nil
      end

      # One line for the log: the contract and its counterexample.
      def log_line : String
        values = @counterexample.join(", ") { |name, value| "#{name}=#{value}" }
        values.empty? ? "#{@contract} did not hold" : "#{@contract} did not hold (#{values})"
      end
    end
  end
end
