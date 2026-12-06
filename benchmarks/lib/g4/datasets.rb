require 'open3'
require_relative 'download'

module G4
  # Loads the two corpora named in the G4 protocol. Each loader returns
  # a hash with :train and :test arrays of [label, text] pairs plus the
  # facts the results file must state.
  module Datasets
    SMS_URLS = ['https://archive.ics.uci.edu/static/public/228/sms+spam+collection.zip'].freeze
    SMS_SHA256 = '1587ea43e58e82b14ff1f5425c88e17f8496bfcdb67a583dbff9eefaf9963ce3'.freeze

    NEWS_OFFICIAL_URL = 'http://qwone.com/~jason/20Newsgroups/20news-bydate.tar.gz'.freeze
    # Internet Archive copy of the same official URL, used only when the
    # official host is unreachable. The checksum check makes the two
    # interchangeable: a different file is rejected either way.
    NEWS_URLS = [NEWS_OFFICIAL_URL, "https://web.archive.org/web/2024id_/#{NEWS_OFFICIAL_URL}"].freeze
    NEWS_SHA256 = '8f1b2514ca22a5ade8fbb9cfa5727df95fa587f4c87b786e15c759fa66d95610'.freeze

    module_function

    def sms(data_dir, seed:, test_fraction: 0.2)
      archive = Download.fetch(SMS_URLS, File.join(data_dir, 'smsspamcollection.zip'), SMS_SHA256)
      dir = extract(archive, File.join(data_dir, 'sms'), %w[unzip -o -q], '-d')
      rows = File.readlines(File.join(dir, 'SMSSpamCollection'), chomp: true, encoding: 'UTF-8')
                 .map { |line| line.split("\t", 2) }
      train, test = Split.stratified(rows, test_fraction: test_fraction, seed: seed)
      { name: 'sms_spam', archive_sha256: SMS_SHA256, source: SMS_URLS.first,
        split: "stratified #{((1 - test_fraction) * 100).round}/#{(test_fraction * 100).round}, seed #{seed}",
        train: train, test: test }
    end

    def newsgroups(data_dir)
      archive = Download.fetch(NEWS_URLS, File.join(data_dir, '20news-bydate.tar.gz'), NEWS_SHA256)
      dir = extract(archive, File.join(data_dir, '20news'), %w[tar -xzf], '-C')
      { name: '20_newsgroups', archive_sha256: NEWS_SHA256, source: NEWS_OFFICIAL_URL,
        split: 'bydate (20news-bydate-train / 20news-bydate-test, as published)',
        text_handling: 'header block removed (everything before the first blank line); ' \
                       'body, quoted replies, and signatures kept',
        train: read_newsgroups(File.join(dir, '20news-bydate-train')),
        test: read_newsgroups(File.join(dir, '20news-bydate-test')) }
    end

    def extract(archive, dir, command, dir_flag)
      FileUtils.mkdir_p(dir)
      _out, err, status = Open3.capture3(*command, archive, dir_flag, dir)
      raise "#{command.first} failed: #{err}" unless status.success?

      dir
    end

    # Files sorted by group then by numeric id so load order is stable.
    def read_newsgroups(dir)
      Dir.children(dir).sort.flat_map do |group|
        Dir.children(File.join(dir, group)).sort_by(&:to_i).map do |file|
          [group, strip_headers(read_text(File.join(dir, group, file)))]
        end
      end
    end

    def read_text(path)
      bytes = File.binread(path)
      utf8 = bytes.dup.force_encoding(Encoding::UTF_8)
      return utf8 if utf8.valid_encoding?

      bytes.force_encoding(Encoding::ISO_8859_1).encode(Encoding::UTF_8)
    end

    def strip_headers(text)
      _headers, body = text.split(/\r?\n\r?\n/, 2)
      body || ''
    end
  end
end
