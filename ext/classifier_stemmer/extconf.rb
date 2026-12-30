require 'mkmf'

# The stemmers are an extension of their own, so stemming does not depend
# on the LSI extension, which NATIVE_VECTOR=true skips.
# rubocop:disable-next Style/GlobalVars
if ENV['COVERAGE']
  # Coverage flags: disable optimization for accurate line coverage
  $CFLAGS << ' -O0 -g --coverage -Wall'
  $LDFLAGS << ' --coverage'
else
  $CFLAGS << ' -O2 -Wall'
  if ENV['CLASSIFIER_SANITIZE']
    $CFLAGS << ' -g -fno-omit-frame-pointer -fsanitize=address,undefined -fno-sanitize-recover=undefined --param asan-stack=0'
    $LDFLAGS << ' -fsanitize=address,undefined'
  end
end

# porter.c keeps Martin Porter's layout, such as
# "if (ends(z, ...)) break; return;" on one line.
append_cflags('-Wno-misleading-indentation')

# Create the Makefile
create_makefile('classifier/stemmer_ext')
