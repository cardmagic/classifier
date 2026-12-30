require 'mkmf'

# rubocop:disable-next Style/GlobalVars
if ENV['COVERAGE']
  # Coverage flags: disable optimization for accurate line coverage
  $CFLAGS << ' -O0 -g --coverage -Wall'
  $LDFLAGS << ' --coverage'
else
  # Optimization flags for performance
  $CFLAGS << ' -O3 -ffast-math -Wall'
  $CFLAGS << ' -ffp-contract=on' if have_macro('__clang__')
  if ENV['CLASSIFIER_SANITIZE']
    $CFLAGS << ' -g -fno-omit-frame-pointer -fsanitize=address,undefined -fno-sanitize-recover=undefined --param asan-stack=0'
    $LDFLAGS << ' -fsanitize=address,undefined'
  end
end

# Create the Makefile
create_makefile('classifier/classifier_ext')
