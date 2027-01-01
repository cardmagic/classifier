require_relative '../test_helper'
require 'fileutils'
require 'open3'
require 'timeout'
require 'tmpdir'

load File.expand_path('../../bin/summarize.rb', __dir__)

class SummarizeTest < Minitest::Test
  SCRIPT = File.expand_path('../../bin/summarize.rb', __dir__)
  LIB = File.expand_path('../../lib', __dir__)

  def setup
    @tmpdir = Dir.mktmpdir
  end

  def teardown
    FileUtils.remove_entry(@tmpdir) if @tmpdir && File.exist?(@tmpdir)
  end

  def test_pipe_prefixed_argument_is_not_executed_as_a_shell_command
    marker = File.join(@tmpdir, 'command-ran')
    out, err, status = run_summarize("|touch #{marker}")

    refute_path_exists marker
    assert_equal 1, status.exitstatus
    assert_empty out
    assert_match(/cannot read/i, err)
  end

  def test_local_html_file_prints_the_expected_summary
    out, _err, status = run_summarize(write_html_page, '2')

    assert_equal 0, status.exitstatus
    assert_equal "Oranges are orange citrus fruit. [...] Apples are red fruit.\n", out
  end

  def test_summary_honors_the_sentence_count_argument
    out, _err, status = run_summarize(write_html_page, '1')

    assert_equal 0, status.exitstatus
    assert_equal "Oranges are orange citrus fruit.\n", out
  end

  def test_script_runs_when_loaded_with_a_relative_program_name
    driver = File.join(@tmpdir, 'load_summary.rb')
    File.write(driver, <<~RUBY)
      $PROGRAM_NAME = ARGV.shift
      load ARGV.shift
    RUBY
    repo_root = File.expand_path('../..', __dir__)
    env = { 'SUPPRESS_LSI_WARNING' => 'true' }
    out, err, status = Timeout.timeout(30) do
      Open3.capture3(env, RbConfig.ruby, '-I', LIB, driver, './bin/summarize.rb', SCRIPT,
                     write_html_page, '2', chdir: repo_root)
    end

    assert_equal 0, status.exitstatus, err
    assert_equal "Oranges are orange citrus fruit. [...] Apples are red fruit.\n", out
  end

  def test_missing_file_argument_prints_usage_and_exits_nonzero
    out, err, status = run_summarize

    assert_equal 1, status.exitstatus
    assert_empty out
    assert_match(/usage:.*FILE/i, err)
  end

  def test_strip_markup_preserves_plain_text
    assert_equal 'plain text', strip_markup('plain text')
  end

  def test_strip_markup_removes_normal_tags
    assert_equal 'hello world', strip_markup('<b>hello</b> world')
  end

  def test_strip_markup_keeps_empty_and_unterminated_angle_brackets
    assert_equal 'a <> b', strip_markup('a <> b')
    assert_equal 'a < b', strip_markup('a < b')
    assert_equal 'a <b', strip_markup('a <b')
  end

  def test_strip_markup_preserves_non_ascii_text_and_encoding
    cleaned = strip_markup('café <b>naïve</b> 日本語')

    assert_equal 'café naïve 日本語', cleaned
    assert_equal Encoding::UTF_8, cleaned.encoding
  end

  def test_strip_markup_handles_overlapping_angle_brackets
    nested = strip_markup('<scr<b>ipt>alert(1)</scr<b>ipt>')

    assert_equal 'ipt>alert(1)ipt>', nested
    refute_includes nested, '<script'

    overlapping = strip_markup('<<b>script>text</scr<b>ipt>')

    assert_equal 'script>textipt>', overlapping
    refute_includes overlapping, '<script'
  end

  def test_strip_markup_scales_linearly_for_long_unterminated_input
    small = '<' * 100_000
    large = '<' * 1_000_000

    assert_equal small, Timeout.timeout(10) { strip_markup(small) }
    assert_equal large, Timeout.timeout(10) { strip_markup(large) }

    small_time = best_time(3) { strip_markup(small) }
    large_time = best_time(2) { strip_markup(large) }

    assert_operator large_time, :<, 5.0, "1M unterminated tags took #{large_time}s"
    assert_operator large_time, :<, [small_time, 0.0005].max * 50,
                    "100k took #{small_time}s, 1M took #{large_time}s"
  end

  def test_strip_markup_scales_linearly_for_multibyte_markup
    fragment = 'é <p>texte accentué</p> '
    expected = 'é texte accentué '
    small = fragment * 2_000
    large = fragment * 64_000

    assert_equal expected * 2_000, Timeout.timeout(10) { strip_markup(small) }
    assert_equal expected * 64_000, Timeout.timeout(10) { strip_markup(large) }

    small_time = best_time(5, clock: Process::CLOCK_PROCESS_CPUTIME_ID) { strip_markup(small) }
    large_time = best_time(5, clock: Process::CLOCK_PROCESS_CPUTIME_ID) { strip_markup(large) }

    assert_operator large_time, :<, 5.0, "64k multibyte fragments took #{large_time}s"
    # 32x the input needs about 32x the process CPU time when scaling linearly (measured ~34x; the
    # larger string misses cache more often) and about 1000x when scaling quadratically. 180x sits
    # between the two with room for machine noise on either side.
    assert_operator large_time, :<, small_time * 180,
                    "2k took #{small_time}s, 64k took #{large_time}s"
  end

  private

  def run_summarize(*args)
    env = { 'SUPPRESS_LSI_WARNING' => 'true' }
    Timeout.timeout(30) do
      Open3.capture3(env, RbConfig.ruby, '-I', LIB, SCRIPT, *args)
    end
  end

  def write_html_page
    path = File.join(@tmpdir, 'page.html')
    File.write(path, <<~HTML)
      <html><body>
      <p>Apples are red fruit.</p>
      <p>Oranges are orange citrus fruit.</p>
      <p>Bananas are yellow tropical fruit.</p>
      </body></html>
    HTML

    path
  end

  def best_time(runs, clock: Process::CLOCK_MONOTONIC, &block)
    runs.times.map do
      started = Process.clock_gettime(clock)
      Timeout.timeout(10, &block)
      Process.clock_gettime(clock) - started
    end.min
  end
end
