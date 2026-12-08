require 'net/http'
require 'time'

require 'providers/fetch_error'
require 'user_agent'

module Providers
  # One GET against a remote source, shared by every provider.
  #
  # The error messages name the source, never the URI. A URI can carry a
  # query string with settings of the user in it, and a message that printed
  # the URI would write those into the log.
  module Http
    OPEN_TIMEOUT = 10
    READ_TIMEOUT = 30

    # A source that answers 429 names the seconds to wait in Retry-After.
    # A short wait is waited out here, so a read of many requests, for
    # example a history, keeps what it has read. A longer wait, or none,
    # fails the read, and the loop tries again at its next cycle.
    RATE_LIMIT_MAX_WAIT = 60
    RATE_LIMIT_ATTEMPTS = 3

    # Added to the wait, so the next request does not come a moment before
    # the source counts it.
    RATE_LIMIT_MARGIN = 1

    # A 429 with the seconds to wait, or nil when the source names none
    class RateLimited < FetchError
      def initialize(message, wait:)
        super(message, status: 429)
        @wait = wait
      end

      attr_reader :wait
    end

    # The body of a successful response. Raises FetchError when the
    # request failed.
    def self.get(uri, source:)
      request(uri, source:, &:body)
    end

    # Writes the body of a successful response into `io`, chunk by chunk,
    # so that no string holds all of it. Raises FetchError when the request
    # failed.
    def self.download(uri, io, source:)
      request(uri, source:) { |response| response.read_body { |chunk| io.write(chunk) } }
      nil
    end

    # Repeats a request that hit the rate limit, as long as the wait is
    # short. The block is called only for a successful response, so a
    # download has written nothing before a repetition.
    def self.request(uri, source:, &)
      attempt = 1

      begin
        request_once(uri, source:, &)
      rescue RateLimited => e
        raise if attempt >= RATE_LIMIT_ATTEMPTS || e.wait.nil? || e.wait > RATE_LIMIT_MAX_WAIT

        attempt += 1
        sleep(e.wait + RATE_LIMIT_MARGIN)
        retry
      end
    end

    # Yields the response once its status is known and before its body is
    # read, and answers what the block answers.
    def self.request_once(uri, source:)
      result = nil

      Net::HTTP.start(
        uri.host,
        uri.port,
        use_ssl: uri.scheme == 'https',
        open_timeout: OPEN_TIMEOUT,
        read_timeout: READ_TIMEOUT,
      ) do |http|
        http.request(Net::HTTP::Get.new(uri, 'User-Agent' => UserAgent.current)) do |response|
          check(response, source)
          result = yield response
        end
      end

      result
    rescue FetchError
      raise
    rescue StandardError => e
      raise FetchError, "#{e.class} from #{uri.host}: #{e.message}"
    end

    def self.check(response, source)
      case response
      when Net::HTTPSuccess
        nil
      when Net::HTTPTooManyRequests
        wait = retry_after(response['Retry-After'])
        raise RateLimited.new(
          "#{response.code} from #{source}, rate limit reached, retry after #{wait || '?'} seconds",
          wait:,
        )
      else
        raise FetchError.new("#{response.code} #{response.message} from #{source}", status: response.code.to_i)
      end
    end

    # Retry-After holds either seconds or an HTTP date. Answers the seconds
    # from now, or nil when the header is missing or cannot be read.
    def self.retry_after(value)
      return if value.nil?
      return value.to_i if value.match?(/\A\s*\d+\s*\z/)

      (Time.httpdate(value) - Time.now).ceil.clamp(0..)
    rescue ArgumentError
      nil
    end

    private_class_method :request, :request_once, :check, :retry_after
  end
end
