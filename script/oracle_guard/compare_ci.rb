# frozen_string_literal: true

require 'yaml'

module OracleGuard
  module_function

  def compare_harness_ci(base_files, head_files)
    findings = []
    harness_jobs(base_files).each do |key, commands|
      path, job = key
      head_commands = harness_jobs(head_files)[key]
      if head_commands.nil?
        findings << Finding.new(path: path, message: "harness CI job #{job} was removed")
        next
      end
      missing = commands - head_commands
      findings << Finding.new(path: path, message: "harness CI job #{job} no longer runs #{missing.join(', ')}") unless missing.empty?
    end
    findings.concat(compare_proof_matrix(base_files, head_files))
    findings
  end

  def harness_jobs(files)
    jobs = {}
    files.each do |path, source|
      next unless workflow_path?(path)

      workflow = parse_workflow(source)
      next unless workflow.is_a?(Hash)

      (workflow['jobs'] || {}).each do |job_name, job|
        commands = harness_commands(job)
        jobs[[path, job_name.to_s]] = commands unless commands.empty?
      end
    end
    jobs
  end

  def parse_workflow(source)
    YAML.safe_load(source, aliases: true)
  rescue Psych::Exception
    nil
  end

  def harness_commands(job)
    return [] unless job.is_a?(Hash)

    commands = []
    Array(job['steps']).each do |step|
      next unless step.is_a?(Hash)

      run = step['run'].to_s
      commands << 'rake test' if run.match?(/\brake test(?!:)/)
      commands << 'test:proofs' if run.include?('test:proofs')
      commands << 'resource_budget' if run.include?('resource_budget')
      commands << 'test/property' if run.include?('test/property')
    end
    commands.uniq
  end

  def compare_proof_matrix(base_files, head_files)
    base_files.filter_map do |path, source|
      next unless workflow_path?(path) && source.include?('test:proofs')

      head_source = head_files[path]
      next if head_source.nil?

      missing = proof_ruby_versions(source) - proof_ruby_versions(head_source)
      Finding.new(path: path, message: "proof job no longer runs on Ruby #{missing.join(', ')}") unless missing.empty?
    end
  end

  def proof_ruby_versions(source)
    workflow = parse_workflow(source)
    return [] unless workflow.is_a?(Hash)

    versions = []
    (workflow['jobs'] || {}).each_value { |job| versions.concat(proof_versions_for_job(job)) }
    versions.uniq
  end

  def proof_versions_for_job(job)
    return [] unless job.is_a?(Hash) && harness_commands(job).include?('test:proofs')

    matrix = Array(job.dig('strategy', 'matrix', 'ruby-version')).map(&:to_s)
    step_versions = proof_step_versions(job)
    return matrix if step_versions.empty?
    return step_versions if matrix.empty?

    step_versions & matrix
  end

  def proof_step_versions(job)
    Array(job['steps']).flat_map do |step|
      next [] unless step.is_a?(Hash) && step['run'].to_s.include?('test:proofs')

      step['if'].to_s.scan(/['"](\d+\.\d+)['"]/).flatten
    end
  end
end
