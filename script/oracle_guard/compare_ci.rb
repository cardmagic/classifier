# frozen_string_literal: true

require 'yaml'

module OracleGuard
  HARNESS_RUN = %r{
    \brake\stest(?!:) |
    test:proofs |
    test:consumer |
    resource_budget |
    test/property
  }x

  module_function

  def compare_harness_ci(base_files, head_files)
    findings = []
    base_files.each do |path, source|
      next unless workflow_path?(path)

      base_jobs = harness_jobs(source)
      next if base_jobs.empty? && path != RESOURCE_BUDGET_WORKFLOW

      head = head_files[path]
      if head.nil?
        findings << Finding.new(path: path, message: 'harness workflow was deleted')
        next
      end
      findings.concat(compare_workflow_triggers(path, source, head))
      findings.concat(compare_harness_jobs(path, base_jobs, harness_jobs(head)))
    end
    findings
  end

  def compare_workflow_triggers(path, base, head)
    return [] if pull_request_workflow?(head) || !pull_request_workflow?(base)

    [Finding.new(path: path, message: 'harness workflow no longer runs on pull requests')]
  end

  def compare_harness_jobs(path, base_jobs, head_jobs)
    base_jobs.filter_map do |name, job|
      head_job = head_jobs[name]
      next Finding.new(path: path, message: "harness CI job #{name} was removed") if head_job.nil?
      next if head_job == job

      Finding.new(path: path, message: "harness CI job #{name} was modified")
    end
  end

  def harness_jobs(source)
    workflow = parse_workflow(source)
    return {} unless workflow.is_a?(Hash)

    (workflow['jobs'] || {}).each_with_object({}) do |(name, job), jobs|
      jobs[name.to_s] = job if harness_job?(job)
    end
  end

  def harness_job?(job)
    return false unless job.is_a?(Hash)

    Array(job['steps']).any? do |step|
      step.is_a?(Hash) && step['run'].to_s.match?(HARNESS_RUN)
    end
  end

  def pull_request_workflow?(source)
    workflow = parse_workflow(source)
    return false unless workflow.is_a?(Hash)

    triggers = workflow['on'] || workflow[true]
    case triggers
    when String then triggers == 'pull_request'
    when Array then triggers.map(&:to_s).include?('pull_request')
    when Hash then triggers.key?('pull_request') || triggers.key?(:pull_request)
    else
      false
    end
  end

  def parse_workflow(source)
    YAML.safe_load(source, aliases: true)
  rescue Psych::Exception
    nil
  end
end
