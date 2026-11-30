require 'digest'
require 'fileutils'
require 'net/http'
require 'uri'

module G4
  # Fetches a dataset archive and refuses to use it unless its SHA-256
  # matches the pinned value.
  module Download
    MAX_REDIRECTS = 5

    module_function

    # Tries each URL in order and returns the path of a verified archive.
    def fetch(urls, path, sha256)
      return path if File.exist?(path) && Digest::SHA256.file(path).hexdigest == sha256

      FileUtils.mkdir_p(File.dirname(path))
      errors = urls.map do |url|
        warn "Downloading #{url}"
        get(url, path)
        digest = Digest::SHA256.file(path).hexdigest
        return path if digest == sha256

        "#{url}: SHA-256 #{digest} does not match #{sha256}"
      rescue StandardError => e
        "#{url}: #{e.class}: #{e.message}"
      end
      FileUtils.rm_f(path)
      raise "Could not download #{File.basename(path)}:\n  #{errors.join("\n  ")}"
    end

    def get(url, path, redirects = MAX_REDIRECTS)
      uri = URI(url)
      Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == 'https',
                                          open_timeout: 30, read_timeout: 300) do |http|
        http.request(Net::HTTP::Get.new(uri)) do |response|
          return follow(response, uri, path, redirects) if response.is_a?(Net::HTTPRedirection)

          response.value
          File.open(path, 'wb') { |file| response.read_body { |chunk| file.write(chunk) } }
        end
      end
    end

    def follow(response, uri, path, redirects)
      raise 'Too many redirects' if redirects.zero?

      get(URI.join(uri, response['location']).to_s, path, redirects - 1)
    end
  end
end
