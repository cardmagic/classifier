module G4
  # Seeded, stratified splits. Ruby's Random is a Mersenne Twister, so a
  # seed gives the same order on any MRI version.
  module Split
    module_function

    # Returns [train, test], keeping each label's share in both parts.
    def stratified(rows, test_fraction:, seed:)
      random = Random.new(seed)
      train = []
      test = []
      by_label(rows).each_value do |group|
        shuffled = group.shuffle(random: random)
        test_size = (group.size * test_fraction).round
        test.concat(shuffled.first(test_size))
        train.concat(shuffled.drop(test_size))
      end
      [train, test]
    end

    # Returns k [train, validation] pairs drawn from rows only.
    def stratified_folds(rows, folds:, seed:)
      random = Random.new(seed)
      assignment = Array.new(folds) { [] }
      by_label(rows).each_value do |group|
        group.shuffle(random: random).each_with_index { |row, i| assignment[i % folds] << row }
      end
      Array.new(folds) do |k|
        [assignment.each_with_index.reject { |_, i| i == k }.flat_map(&:first), assignment[k]]
      end
    end

    # Stratified subsample of at most size rows, used to cap LSI training.
    def stratified_sample(rows, size:, seed:)
      return rows if rows.size <= size

      _rest, sample = stratified(rows, test_fraction: size.fdiv(rows.size), seed: seed)
      sample
    end

    def by_label(rows)
      rows.group_by(&:first).sort.to_h
    end
  end
end
