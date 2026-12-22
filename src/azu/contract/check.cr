# `require "azu/contract/check"`: `Azu::Contract.check`, which sends the property cases of a request contract to an
# endpoint through the in-process test client. For specs: it loads azu/testing.
require "./contract"
require "../testing/testing"

module Azu
  module Contract
    # What `Contract.check` found: the cases sent, and those the endpoint answered wrongly, each with the smallest
    # case that still fails.
    struct CheckReport
      # A case the endpoint answered wrongly: what was sent, the status, why it is wrong, and the shrunk case.
      record Failure, sent : Properties::Case, status : Int32, reason : String, shrunk : Hash(String, JSON::Any), body : String do
        def to_s(io : IO) : Nil
          io << reason << " (" << status << "): " << shrunk.to_json
        end
      end

      getter seed : Int64
      getter cases : Array(Properties::Case)
      getter failures : Array(Failure)

      def initialize(@seed : Int64, @cases : Array(Properties::Case), @failures : Array(Failure))
      end

      def ok? : Bool
        @failures.empty?
      end

      # The failures for a person, with the seed that repeats them.
      def to_s(io : IO) : Nil
        if ok?
          io << @cases.size << " cases passed (seed " << @seed << ")"
          return
        end
        io << @failures.size << " of " << @cases.size << " cases failed (seed " << @seed << "):"
        @failures.each { |failure| io << "\n  " << failure }
      end
    end

    # Sends each case of `Contract.properties(type, seed:, count:)` as a JSON body to `method path` and checks the
    # answer: a case the contract accepts must not answer 5xx (an exception, `contract_violated`), and a case it
    # refuses must answer 400 or 422 (it never reaches the endpoint's code). Each failure is shrunk: fields go back to
    # the first case's values, or are left out, while the endpoint still answers wrongly.
    #
    # ```
    # client = Azu::Testing::Client.new(app)
    # report = Azu::Contract.check(client, SignUpRequest, "POST", "/sign_up", seed: 42)
    # report.ok?.should be_true, failure_message: report.to_s
    # ```
    def self.check(client : Testing::Client, type : T.class, method : String, path : String, *,
                   seed : Int = Random.new_seed, count : Int32 = 100, headers : HTTP::Headers? = nil) : CheckReport forall T
      cases = properties(type, seed, count)
      baseline = cases.find(&.valid?).try(&.params) || {} of String => JSON::Any
      failures = cases.compact_map do |sent|
        response = client.request(method, path, headers: headers, json: sent.params)
        reason = wrong(sent.valid?, response.status_code) || next
        shrunk = shrink(client, type, method, path, headers, sent.params, baseline, sent.valid?)
        CheckReport::Failure.new(sent, response.status_code, reason, shrunk, response.body)
      end
      CheckReport.new(seed.to_i64, cases, failures)
    end

    # Why the answer is wrong for a case the contract accepts (`valid`) or refuses, or nil.
    private def self.wrong(valid : Bool, status : Int32) : String?
      if valid
        "the contract accepts this case and the endpoint answered #{status >= 500 ? "an error" : status}" if status >= 500
      else
        "the contract refuses this case and the endpoint answered #{status}" unless {400, 422}.includes?(status)
      end
    end

    # The smallest change to `baseline` that still fails the same way: each field of `params` that differs is put
    # back to its baseline value (or left out), one at a time, while the case keeps its label and its wrong answer.
    private def self.shrink(client : Testing::Client, type : T.class, method : String, path : String, headers : HTTP::Headers?,
                            params : Hash(String, JSON::Any), baseline : Hash(String, JSON::Any), valid : Bool) : Hash(String, JSON::Any) forall T
      current = params.dup
      current.keys.each do |name|
        candidates = [] of Hash(String, JSON::Any)
        if base = baseline[name]?
          candidates << current.merge({name => base}) unless current[name] == base
        end
        candidates << current.reject(name)
        candidates.each do |candidate|
          next unless Structured.parse(type, candidate.to_json).ok? == valid
          response = client.request(method, path, headers: headers, json: candidate)
          next unless wrong(valid, response.status_code)
          current = candidate
          break
        end
      end
      current
    end
  end
end
