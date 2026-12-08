require 'spec_helper'
require 'stringio'
require 'providers/http'

describe Providers::Http do
  let(:uri) { URI('https://example.com/data') }
  let(:ok) { { status: 200, body: 'ok' } }

  before { allow(described_class).to receive(:sleep) }

  def rate_limited(retry_after)
    { status: 429, headers: retry_after ? { 'Retry-After' => retry_after } : {} }
  end

  def fetch = described_class.get(uri, source: 'Example')

  describe 'rate limit' do
    it 'waits the time the source names and repeats the request' do
      stub_request(:get, uri).to_return(rate_limited('8'), ok)

      expect(fetch).to eq('ok')
      expect(described_class).to have_received(:sleep).with(9).once
    end

    it 'gives up after the last attempt' do
      stub_request(:get, uri).to_return(rate_limited('8'))

      expect { fetch }.to raise_error(Providers::FetchError, /rate limit reached, retry after 8 seconds/)
      expect(a_request(:get, uri)).to have_been_made.times(described_class::RATE_LIMIT_ATTEMPTS)
    end

    it 'does not wait out a long wait' do
      stub_request(:get, uri).to_return(rate_limited('120'))

      expect { fetch }.to raise_error(Providers::FetchError) { |error| expect(error.status).to eq(429) }
      expect(described_class).not_to have_received(:sleep)
    end

    it 'does not wait when the source names no time' do
      stub_request(:get, uri).to_return(rate_limited(nil))

      expect { fetch }.to raise_error(Providers::FetchError, /retry after \? seconds/)
      expect(described_class).not_to have_received(:sleep)
    end

    it 'does not wait when the time cannot be read' do
      stub_request(:get, uri).to_return(rate_limited('soon'))

      expect { fetch }.to raise_error(Providers::FetchError, /retry after \? seconds/)
      expect(described_class).not_to have_received(:sleep)
    end

    context 'with an HTTP date' do
      let(:now) { Time.utc(2026, 12, 8, 7, 0, 0) }

      before { allow(Time).to receive(:now).and_return(now) }

      it 'waits until that time' do
        stub_request(:get, uri).to_return(rate_limited((now + 20).httpdate), ok)

        fetch

        expect(described_class).to have_received(:sleep).with(21)
      end

      it 'repeats at once when the time has passed' do
        stub_request(:get, uri).to_return(rate_limited((now - 5).httpdate), ok)

        fetch

        expect(described_class).to have_received(:sleep).with(1)
      end
    end

    it 'writes nothing of a download before the repetition' do
      stub_request(:get, uri).to_return(rate_limited('8'), ok)
      io = StringIO.new

      described_class.download(uri, io, source: 'Example')

      expect(io.string).to eq('ok')
    end
  end
end
