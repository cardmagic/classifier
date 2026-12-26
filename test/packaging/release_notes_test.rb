require_relative '../test_helper'
require 'fileutils'
require 'open3'
require 'tmpdir'

class ReleaseNotesTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  SCRIPT = File.join(ROOT, 'script/release_notes.rb')
  CHANGELOG = <<~MARKDOWN.freeze
    # Changelog

    ## Unreleased

    ## 1.10.0 - 2026-02-01

    - Second release.

    ```ruby
    ## a comment in an example
    ```

    ## 1.1.0 - 2026-01-01

    - First release.
  MARKDOWN

  def test_prints_only_the_section_of_the_tag
    output, error, status = release_notes('v1.10.0')

    assert_predicate status, :success?, error
    assert_equal "- Second release.\n\n```ruby\n## a comment in an example\n```\n", output
  end

  def test_prints_the_last_section
    output, error, status = release_notes('v1.1.0', version: '1.1.0')

    assert_predicate status, :success?, error
    assert_equal "- First release.\n", output
  end

  def test_rejects_a_tag_that_does_not_match_the_version_file
    assert_rejected 'lib/classifier/version.rb', release_notes('v1.10.0', version: '1.1.0', locked: '1.10.0')
  end

  def test_rejects_a_tag_that_does_not_match_the_lockfile
    assert_rejected 'Gemfile.lock', release_notes('v1.10.0', locked: '1.1.0')
  end

  def test_rejects_a_tag_without_a_changelog_section
    assert_rejected 'CHANGELOG.md', release_notes('v1.2.0', version: '1.2.0')
  end

  def test_rejects_an_empty_changelog_section
    changelog = CHANGELOG.sub("- First release.\n", '')

    assert_rejected 'CHANGELOG.md', release_notes('v1.1.0', version: '1.1.0', changelog: changelog)
  end

  def test_rejects_a_changelog_section_without_a_date
    changelog = CHANGELOG.sub('2026-01-01', 'YYYY-MM-DD')

    assert_rejected 'CHANGELOG.md', release_notes('v1.1.0', version: '1.1.0', changelog: changelog)
  end

  def test_rejects_a_tag_without_the_v_prefix
    assert_rejected 'vX.Y.Z', release_notes('1.10.0')
  end

  def test_accepts_the_current_version_of_this_repository
    _output, error, status = Open3.capture3(RbConfig.ruby, SCRIPT, "v#{Classifier::VERSION}", chdir: ROOT)

    assert_predicate status, :success?, error
  end

  private

  def assert_rejected(reason, result)
    output, error, status = result

    refute_predicate status, :success?
    assert_empty output
    assert_includes error, reason
  end

  def release_notes(tag, version: '1.10.0', locked: version, changelog: CHANGELOG)
    Dir.mktmpdir do |directory|
      FileUtils.mkdir_p(File.join(directory, 'lib/classifier'))
      File.write(File.join(directory, 'lib/classifier/version.rb'), "module Classifier\n  VERSION = '#{version}'.freeze\nend\n")
      File.write(File.join(directory, 'Gemfile.lock'), "PATH\n  remote: .\n  specs:\n    classifier (#{locked})\n      rake\n")
      File.write(File.join(directory, 'CHANGELOG.md'), changelog)
      Open3.capture3(RbConfig.ruby, SCRIPT, tag, chdir: directory)
    end
  end
end
