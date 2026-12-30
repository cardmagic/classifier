#!/usr/bin/env ruby

begin
        require 'rubygems'
        require 'classifier'
rescue
        require 'classifier'
end

def strip_markup(text)
  result = text.byteslice(0, 0)
  index = 0
  size = text.bytesize

  while index < size
    open_index = text.byteindex('<', index)
    unless open_index
      result << text.byteslice(index, size - index)
      break
    end

    result << text.byteslice(index, open_index - index) if open_index > index
    close_index = text.byteindex('>', open_index + 1)

    unless close_index
      result << text.byteslice(open_index, size - open_index)
      break
    end

    if close_index == open_index + 1
      result << '<'
      index = open_index + 1
    else
      index = close_index + 1
    end
  end

  result
end

if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
  if ARGV.empty?
    warn "Usage: #{$PROGRAM_NAME} FILE [SENTENCE_COUNT]"
    exit 1
  end

  num = ARGV[1].to_i
  num = 10 if num < 1

  begin
    text = File.read(ARGV.first)
  rescue SystemCallError => e
    warn "Cannot read #{ARGV.first}: #{e.message}"
    exit 1
  end

  puts strip_markup(text).gsub(/[\s]+/, ' ').summary(num)
end
