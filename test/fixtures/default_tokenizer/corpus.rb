# frozen_string_literal: true

# Inputs for the default-tokenizer fixtures. Changing anything here invalidates
# the generated files next to it (see generate.rb).
module DefaultTokenizerFixtures
  SEED = 42

  CATEGORIES = %w[Spam Ham Sports].freeze

  TRAINING = {
    'Spam' => ['Buy viagra cheap pills now!!!', 'You won $1,000,000 -- claim your prize today',
               'FREE entry: win a brand-new car, text WIN to 80082', 'Cheap meds, no prescription needed'],
    'Ham' => ['Meeting tomorrow at 3pm in the main office', 'Quarterly report attached, please review',
              "Can't make lunch; let's reschedule for Friday", 'The project update is on the wiki'],
    'Sports' => ['The team won the game in overtime', 'Goal! The striker scored twice before half-time',
                 'Coach praised the players after the match', 'Season tickets for the home games are on sale']
  }.freeze

  QUERIES = ['Cheap pills, buy now', 'Report for the meeting on Friday', 'The striker scored a goal',
             'win a free car', 'Café naïve New York', '東京は日本の首都', 'zzz qqq', ''].freeze

  TOKEN_CORPUS = [
    'Hello (greeting\'s), with {braces} < >...?',
    "Don't stop-believing; it's a well-known e-mail re-entry",
    'Café naïve New York résumé Zoë',
    '東京は日本の首都',
    '北京是中国的首都。我爱北京天安门',
    'Numbers 42 3.14 1,000,000 2nd 10x 007',
    'a an the of to in it is on at by up go do so',
    'win win WIN winning winner wins won',
    'C++ C# .NET node.js foo_bar __init__',
    'email@example.com http://example.com/path?q=1&r=2 #hashtag @user',
    "tabs\tand\nnewlines\r\nand   spaces",
    '!!! ??? ... --- $$$ %%% ^^^',
    'The New York Times reported that New York is big',
    'I am the very model of a modern Major-General',
    'Ünïcödé ÀÉÎÕÜ ß ﬁ Ωmega',
    '',
    '   '
  ].freeze
end
