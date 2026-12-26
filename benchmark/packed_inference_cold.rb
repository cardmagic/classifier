# Run with a baseline Classifier checkout and public classifier-models:
# ruby -Ilib benchmark/packed_inference_cold.rb /path/to/old/classifier /path/to/models
require 'json'
require 'open3'
require 'rbconfig'

baseline = File.expand_path(ARGV.fetch(0))
candidate = File.expand_path('..', __dir__)
models = File.expand_path(ARGV.fetch(1))
text = 'Meeting later today and please bring the report with you'
ruby = RbConfig.ruby
roots = [baseline, candidate]

%w[sms-spam-filter imdb-sentiment language-detection].each do |name|
  path = File.join(models, "#{name}.json")
  [1, 100, 1000].each do |count|
    times = [[], []]
    reference = nil
    3.times do |trial|
      [0, 1].rotate(trial).each do |index|
        root = roots[index]
        command = [ruby, "-I#{root}/lib", "#{root}/exe/classifier", '-f', path]
        command << text if count == 1
        input = count == 1 ? '' : "#{text}\n" * count
        start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        output, error, status = Open3.capture3(*command, stdin_data: input)
        times[index] << Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
        raise error unless status.success?

        reference ||= output
        raise "CLI output mismatch: #{name} (#{count} lines)" unless output == reference
      end
    end
    puts JSON.generate(model: name, lines: count, baseline_seconds: times[0].sort[1], candidate_seconds: times[1].sort[1])
  end

  # Train then classify once in each iteration. Every iteration invalidates
  # a cache and measures the next call, not a warmed scoring loop.
  code = <<~'CHILD'
    require 'classifier'
    require 'json'
    model = Classifier::Bayes.from_json(File.read(ARGV.fetch(0)))
    text = ARGV.fetch(1)
    model.classify(text)
    model.classify(text)
    times = []
    scores = []
    10.times do
      model.train(model.categories.first, text)
      start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      scores << model.classifications(text)
      times << Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
    end
    puts JSON.generate(ms: times.sort[5] * 1000, scores: scores)
  CHILD
  results = roots.map do |root|
    output, error, status = Open3.capture3(ruby, "-I#{root}/lib", '-e', code, path, text)
    raise error unless status.success?

    JSON.parse(output)
  end
  raise "Post-training score mismatch: #{name}" unless results[0]['scores'] == results[1]['scores']

  puts JSON.generate(model: name, baseline_post_training_ms: results[0]['ms'], candidate_post_training_ms: results[1]['ms'])
end
