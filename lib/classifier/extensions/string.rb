# Author::    Lucas Carlson  (mailto:lucas@rufy.com)
# Copyright:: Copyright (c) 2005 Lucas Carlson
# License::   LGPL

require 'classifier/stemmer'
require 'classifier/extensions/word_hash'
require 'classifier/extensions/stem_word'

class Object
  def prepare_category_name
    to_s.gsub('_', ' ').capitalize.intern
  end
end
