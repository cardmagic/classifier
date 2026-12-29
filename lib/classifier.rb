#--
# Copyright (c) 2005 Lucas Carlson
#
# Permission is hereby granted, free of charge, to any person obtaining
# a copy of this software and associated documentation files (the
# "Software"), to deal in the Software without restriction, including
# without limitation the rights to use, copy, modify, merge, publish,
# distribute, sublicense, and/or sell copies of the Software, and to
# permit persons to whom the Software is furnished to do so, subject to
# the following conditions:
#
# The above copyright notice and this permission notice shall be
# included in all copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
# EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
# MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND
# NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE
# LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION
# OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION
# WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
#++
# Author::    Lucas Carlson  (mailto:lucas@rufy.com)
# Copyright:: Copyright (c) 2005 Lucas Carlson
# License::   LGPL

require 'rubygems'
require 'classifier/version'
require 'classifier/errors'
require 'classifier/contracts'
require 'classifier/tokenizer'
require 'classifier/storage'
require 'classifier/locked_save'
require 'classifier/streaming'
require 'classifier/parallel_batch'
require 'classifier/extensions/string'
require 'classifier/extensions/vector'
require 'classifier/bayes'
require 'classifier/lsi'
require 'classifier/knn'
require 'classifier/tfidf'
require 'classifier/logistic_regression'
require 'classifier/logistic_regression/training'
require 'classifier/config'
require 'classifier/evaluation'
