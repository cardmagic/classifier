tag = ARGV.fetch(0)
version = tag[/\Av(\d+\.\d+\.\d+)\z/, 1]
abort "The tag #{tag} does not have the form vX.Y.Z" unless version

code_version = File.read('lib/classifier/version.rb', encoding: 'UTF-8')[/VERSION = '([^']+)'/, 1]
abort "lib/classifier/version.rb has #{code_version.inspect}, but the tag is #{tag}" unless code_version == version

locked_version = File.read('Gemfile.lock', encoding: 'UTF-8')[/^    classifier \(([^)]+)\)$/, 1]
abort "Gemfile.lock has #{locked_version.inspect}, but the tag is #{tag}" unless locked_version == version

sections = File.read('CHANGELOG.md', encoding: 'UTF-8').split(/^(?=## (?:Unreleased|\d+\.\d+))/)
section = sections.find { |text| text.match?(/\A## #{Regexp.escape(version)} - \d{4}-\d{2}-\d{2}$/) }
notes = section.to_s.lines.drop(1).join.strip
abort "CHANGELOG.md has no entries for #{version}" if notes.empty?

puts notes
