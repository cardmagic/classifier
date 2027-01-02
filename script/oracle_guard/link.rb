# frozen_string_literal: true

require_relative 'http'

module OracleGuard
  module_function

  def github_next_link(response)
    header = response.respond_to?(:[]) ? response['link'].to_s : ''
    return nil if header.empty?

    next_urls = []
    split_link_header(header).each do |part|
      url, params = parse_link_value(part)
      next_urls << url if link_rel_values(params).include?('next')
    end
    raise ApiError, 'GitHub API returned more than one rel=next link' if next_urls.size > 1

    next_urls.first
  end

  def split_link_header(header)
    parts = []
    current = +''
    quoted = false
    header.each_char do |char|
      quoted = !quoted if char == '"'
      if char == ',' && !quoted
        parts << current.strip
        current = +''
      else
        current << char
      end
    end
    raise ApiError, 'GitHub API returned an unexpected Link header' if quoted

    parts << current.strip
    raise ApiError, 'GitHub API returned an unexpected Link header' if parts.any?(&:empty?)

    parts
  end

  def parse_link_value(part)
    match = part.match(/\A<([^>]+)>\s*(.*)\z/)
    raise ApiError, 'GitHub API returned an unexpected Link header' unless match

    rest = match[2].to_s
    raise ApiError, 'GitHub API returned an unexpected Link header' unless rest.empty? || rest.start_with?(';')

    [match[1], parse_link_params(rest)]
  end

  def parse_link_params(rest)
    return [] if rest.empty?

    rest.split(';', -1).drop(1).map do |raw|
      param = raw.strip
      raise ApiError, 'GitHub API returned an unexpected Link header' if param.empty?

      name, value = param.split(/\s*=\s*/, 2)
      raise ApiError, 'GitHub API returned an unexpected Link header' if name.to_s.empty?

      [name.downcase, unquote_link_value(value)]
    end
  end

  def unquote_link_value(value)
    return nil if value.nil?

    text = value.strip
    if text.start_with?('"')
      raise ApiError, 'GitHub API returned an unexpected Link header' unless text.end_with?('"') && text.size >= 2

      text[1..-2]
    else
      text
    end
  end

  def link_rel_values(params)
    rel = params.find { |name, _value| name == 'rel' }
    rel ? rel[1].to_s.downcase.split : []
  end

  def advance_pagination(batch, response, seen, error_class)
    nxt = github_next_link(response)
    raise error_class, 'GitHub API returned an empty page that still has rel=next' if batch.empty? && nxt
    return nil unless nxt

    normalized = github_uri(nxt).to_s
    raise error_class, 'GitHub API returned a repeated next URL' if seen.include?(normalized)

    seen << normalized
    nxt
  end
end
