# Writes words.tsv: each word with the stem that fast-stemmer 1.0.2 gives
# (Porter) and the stem that Snowball's libstemmer 2.2.0 gives (Porter2,
# "english"). test/stemmer/stemmer_test.rb checks both of classifier's
# stemmers against it.
#
# Needs the fast-stemmer gem 1.0.2 and libstemmer 2.2.0 (Debian and Ubuntu
# package libstemmer0d):
#
#   gem install fast-stemmer -v 1.0.2
#   ruby test/fixtures/stemmer/generate.rb [word-list]
#
# With no word list it keeps the words already in words.tsv. Set LIBSTEMMER
# to the library's path if it is not /usr/lib/x86_64-linux-gnu/libstemmer.so.0d.

require 'fiddle'
require 'fiddle/import'

gem 'fast-stemmer', '1.0.2'
require 'fast_stemmer'

module Libstemmer
  extend Fiddle::Importer

  dlload ENV.fetch('LIBSTEMMER', '/usr/lib/x86_64-linux-gnu/libstemmer.so.0d')
  extern 'void* sb_stemmer_new(const char*, const char*)'
  extern 'void* sb_stemmer_stem(void*, const char*, int)'
  extern 'int sb_stemmer_length(void*)'
end

DIR = __dir__
FILE = File.join(DIR, 'words.tsv')

words =
  if ARGV[0]
    File.readlines(ARGV[0], chomp: true)
  else
    File.readlines(FILE, chomp: true).reject { |line| line.start_with?('#') }.map { |line| line.split("\t").first }
  end
words = words.reject { |w| w.empty? || w.match?(/[\t\n\0]/) }.uniq

english = Libstemmer.sb_stemmer_new('english', 'UTF_8')
abort 'libstemmer has no english stemmer' if english.null?

File.open(FILE, 'w') do |out|
  out.puts '# word, Porter stem (fast-stemmer 1.0.2), Porter2 stem (libstemmer 2.2.0 english).'
  out.puts '# Made by test/fixtures/stemmer/generate.rb.'
  words.each do |word|
    bytes = word.b
    result = Libstemmer.sb_stemmer_stem(english, bytes, bytes.bytesize)
    porter2 = result.to_s(Libstemmer.sb_stemmer_length(english))
    out.puts [word.b, Stemmer.stem_word(word), porter2.b].join("\t")
  end
end
puts "wrote #{words.size} words to #{FILE}"
