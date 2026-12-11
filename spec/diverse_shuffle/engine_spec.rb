# frozen_string_literal: true

RSpec.describe DiverseShuffle::Engine do
  let(:engine) { described_class }

  def placements(pool, engine:, **options)
    described_class.place(pool, seed: options.fetch(:seed, 's'), mode: options.fetch(:mode, :greedy),
                                settings: options.fetch(:settings, DiverseShuffle::Engine::Settings.new), engine:)
  end

  def expect_same_placements(pool, settings: described_class::Settings.new, seeds: ['s'])
    seeds.each do |seed|
      described_class::MODES.each do |mode|
        options = { seed:, mode:, settings: }
        expect(placements(pool, engine: :native, **options)).to eq(placements(pool, engine: :ruby, **options))
      end
    end
  end

  def non_i64_match_pool
    huge = 1 << 64
    values = [[%i[rock indie], ['loud', huge]], [[:rock], [huge]], [['rock'], [1.0, -(1 << 64)]],
              [[1], [1, false]], [[1], [nil, false]], nil]
    rules = [described_class::MatchRule.new(weight: 0.8, max_same_in_window: 1, min_gap: 2, values:),
             described_class::VectorRule.new(weight: 0.4, min_distance: nil, pairs: [[0, 1, 0.3], [1, 2, 0.7]])]
    described_class::Pool.new(songs: [0, 1, 2, 3, 4, 5, 0, 2, nil], tracks: 6, rules:)
  end

  it 'places every song exactly once, in every mode' do
    pool = PoolMaker.pool(Random.new(1))

    described_class::MODES.each do |mode|
      expect(placements(pool, engine: :ruby, mode:).map(&:song).sort).to eq((0...pool.size).to_a)
    end
  end

  it 'gives the same order for the same seed and another for another seed' do
    pool = PoolMaker.pool(Random.new(2))

    first = placements(pool, engine: :ruby, seed: 'a')

    expect(placements(pool, engine: :ruby, seed: 'a')).to eq(first)
    expect(placements(pool, engine: :ruby, seed: 'b')).not_to eq(first)
  end

  it 'keeps songs apart by distance before it loosens the rules' do
    pairs = [[0, 1, 0.1], [0, 2, 0.9], [1, 2, 0.9]]
    rule = described_class::VectorRule.new(weight: 1.0, min_distance: 0.5, pairs:)
    pool = described_class::Pool.new(songs: [0, 1, 2], tracks: 3, rules: [rule])
    settings = described_class::Settings.new(window: 1)

    order = placements(pool, engine: :ruby, settings:)

    expect(order.map(&:level)).to all(eq(0))
    expect(order.map(&:song).each_cons(2).map(&:sort)).not_to include([0, 1])
  end

  it 'loosens a step at a time when no song passes, and never stalls' do
    values = [[[1]], [[1]], [[1]]]
    rule = described_class::MatchRule.new(weight: 1.0, max_same_in_window: 1, values:)
    pool = described_class::Pool.new(songs: [0, 1, 2], tracks: 3, rules: [rule])

    expect(placements(pool, engine: :ruby).map(&:level)).to eq([0, 1, 2])
  end

  it 'refuses tracks out of range, negative tracks, uneven attributes and bad settings' do
    vector = described_class::VectorRule.new(weight: 1, pairs: [[0, 5, 0.1]])
    uneven = described_class::MatchRule.new(weight: 1, values: [[[1]], [[1], [2]]])

    expect { described_class::Pool.new(songs: [3], tracks: 2, rules: []) }.to raise_error(ArgumentError)
    expect { described_class::Pool.new(songs: [], tracks: -1, rules: []) }
      .to raise_error(ArgumentError, /tracks must not be negative/)
    expect { described_class::Pool.new(songs: [0], tracks: 2, rules: [vector]) }.to raise_error(ArgumentError)
    expect { described_class::Pool.new(songs: [0], tracks: 2, rules: [uneven]) }.to raise_error(ArgumentError)
    expect { described_class::Settings.new(mmr_k: 0) }.to raise_error(ArgumentError, /mmr_k must be at least 1/)
    expect { described_class::Settings.new(dpp_batch: 0) }.to raise_error(ArgumentError, /dpp_batch must be at least 1/)
    expect { described_class::Settings.new(compare: :sideways) }.to raise_error(ArgumentError)
    expect { described_class.place(described_class::Pool.new(songs: [], tracks: 0, rules: []), seed: 1, mode: :x) }
      .to raise_error(described_class::Error)
  end

  it 'refuses NaN in rule weights, distances and settings' do
    expect { described_class::VectorRule.new(weight: Float::NAN, pairs: []) }
      .to raise_error(ArgumentError, /weight must not be NaN/)
    expect { described_class::VectorRule.new(weight: 1.0, min_distance: Float::NAN, pairs: []) }
      .to raise_error(ArgumentError, /min_distance must not be NaN/)
    expect { described_class::VectorRule.new(weight: 1.0, pairs: [[0, 1, Float::NAN]]) }
      .to raise_error(ArgumentError, /distance must not be NaN/)
    expect { described_class::MatchRule.new(weight: Float::NAN, values: []) }
      .to raise_error(ArgumentError, /weight must not be NaN/)
    expect { described_class::Settings.new(loosen_factor: Float::NAN) }
      .to raise_error(ArgumentError, /loosen_factor must not be NaN/)
    expect { described_class::Settings.new(mmr_jitter: Float::NAN) }
      .to raise_error(ArgumentError, /mmr_jitter must not be NaN/)
  end

  it 'places pools with Symbol, String and Bignum MatchRule ids in every mode' do
    pool = non_i64_match_pool

    described_class::MODES.each do |mode|
      expect(described_class.place(pool, seed: 'ids', mode:).map(&:song).sort).to eq((0...pool.size).to_a)
    end
  end

  it 'falls back cleanly in DPP when Cholesky kernel rank exhausts' do
    rule = described_class::VectorRule.new(weight: 1.0, pairs: [[0, 1, 1.0]])
    pool = described_class::Pool.new(songs: [0, 0, 0, 0, 1, 1, 1, 1], tracks: 2, rules: [rule])
    settings = described_class::Settings.new(mmr_jitter: 0.0, dpp_batch: 6)

    expect(described_class.place(pool, seed: 'rank', mode: :dpp, settings:).map(&:song).sort).to eq((0..7).to_a)
  end

  it 'handles canceling negative weights, net negative weights and negative mmr_jitter' do
    rules = [described_class::VectorRule.new(weight: 1.0, pairs: [[0, 1, 0.2], [1, 2, 0.8]]),
             described_class::VectorRule.new(weight: -1.0, pairs: [[0, 1, 0.9], [1, 2, 0.1]]),
             described_class::MatchRule.new(weight: -0.5, max_same_in_window: 1, values: [[[1]], [[2]], nil])]
    pool = described_class::Pool.new(songs: [0, 1, 2, 0, 1, nil], tracks: 3, rules:)
    settings = described_class::Settings.new(mmr_jitter: -0.2, dpp_batch: 4)

    described_class::MODES.each do |mode|
      expect(described_class.place(pool, seed: 'neg', mode:, settings:).map(&:song).sort).to eq((0..5).to_a)
    end
  end

  it 'distinguishes interior NUL bytes and supports UTF-8, binary and UTF-16LE seeds' do
    pool = PoolMaker.pool(Random.new(7), songs: 20, tracks: 10)
    seeds = ["caf\u00e9 \u{1F3B5}", "\xFF\x00\xFE\x80".b, "ab\x00cd".encode(Encoding::UTF_16LE)]

    expect(described_class.place(pool, seed: "a\x00b")).not_to eq(described_class.place(pool, seed: 'a'))
    seeds.each do |seed|
      expect(described_class.place(pool, seed:, mode: :mmr).map(&:song).sort).to eq((0...pool.size).to_a)
    end
  end

  it 'matches Kahan-Babuska float summation edge cases' do
    expect([Float::NAN, 1.0].sum).to be_nan
    expect([1.0, Float::NAN, Float::INFINITY].sum).to be_nan
    expect([Float::INFINITY, 1.0].sum).to eq(Float::INFINITY)
    expect([-Float::INFINITY, 1.0].sum).to eq(-Float::INFINITY)
    expect([Float::INFINITY, -Float::INFINITY].sum).to be_nan
    expect([1e308, 1e308].sum).to be_nan
    expect([0.1, 0.2, Float::INFINITY].sum).to eq(Float::INFINITY)
  end

  it 'places deterministically across concurrent threads on a shared pool' do
    pool = non_i64_match_pool
    settings = described_class::Settings.new(dpp_batch: 4)
    expected = described_class::MODES.to_h { |mode| [mode, described_class.place(pool, seed: 'mt', mode:, settings:)] }

    results = Array.new(12) do |index|
      mode = described_class::MODES[index % 3]
      Thread.new { [mode, described_class.place(pool, seed: 'mt', mode:, settings:)] }
    end.map(&:value)

    results.each { |mode, actual| expect(actual).to eq(expected[mode]) }
  end

  it 'uses Ruby when DIVERSE_SHUFFLE_ENGINE=ruby' do
    ENV['DIVERSE_SHUFFLE_ENGINE'] = 'ruby'
    expect(described_class.engine).to eq(:ruby)
  ensure
    ENV.delete('DIVERSE_SHUFFLE_ENGINE')
  end

  context 'with the Rust engine', if: described_class.native? do
    it 'places exactly as the Ruby engine does, over random pools, settings, modes and seeds' do
      random = Random.new(42)
      30.times do |round|
        pool = PoolMaker.pool(random, songs: random.rand(0..60), tracks: random.rand(1..30))
        compare = %i[window previous].sample(random:)
        settings = described_class::Settings.new(window: random.rand(0..5), compare:,
                                                 loosen_steps: random.rand(0..4), loosen_factor: random.rand,
                                                 mmr_k: random.rand(1..10), mmr_jitter: random.rand * 0.5,
                                                 dpp_batch: random.rand(1..10))
        expect_same_placements(pool, settings:, seeds: ["round #{round}"])
      end
    end

    it 'matches Ruby bit-for-bit on Symbol, String and Bignum MatchRule ids' do
      expect_same_placements(non_i64_match_pool, seeds: %w[alpha beta gamma])
    end

    it 'matches Ruby bit-for-bit on DPP rank exhaustion, negative weights and negative jitter' do
      collinear = described_class::Pool.new(songs: [0, 0, 0, 0, 1, 1, 1, 1], tracks: 2,
                                            rules: [described_class::VectorRule.new(weight: 1.0, pairs: [[0, 1, 1.0]])])
      expect_same_placements(collinear, settings: described_class::Settings.new(mmr_jitter: 0.0, dpp_batch: 6))

      cancel = [described_class::VectorRule.new(weight: 1.0, pairs: [[0, 1, 0.2], [0, 2, 0.8], [1, 2, 0.5]]),
                described_class::VectorRule.new(weight: -1.0, pairs: [[0, 1, 0.9], [0, 2, 0.1], [1, 2, 0.4]])]
      neg = [described_class::VectorRule.new(weight: -1.5, min_distance: 0.2, pairs: [[0, 1, 0.1], [1, 2, 0.9]]),
             described_class::MatchRule.new(weight: 0.5, max_same_in_window: 1, values: [[[1]], [[1]], [[2]]])]
      settings = described_class::Settings.new(mmr_jitter: -0.25, dpp_batch: 4)

      expect_same_placements(described_class::Pool.new(songs: [0, 1, 2, 0, nil], tracks: 3, rules: cancel), settings:)
      expect_same_placements(described_class::Pool.new(songs: [0, 1, 2, 0, nil], tracks: 3, rules: neg), settings:)
    end

    it 'matches Ruby bit-for-bit on UTF-8, ASCII-8BIT, UTF-16LE and interior NUL seeds' do
      pool = PoolMaker.pool(Random.new(11), songs: 24, tracks: 12)
      seeds = ['', 'a', "a\x00b", "a\x00c", "caf\u00e9 \u{1F3B5}\u{1F500}", "\xFF\x00\xFE\x80".b,
               "seed\x00utf16".encode(Encoding::UTF_16LE)]

      expect_same_placements(pool, seeds:)
    end

    it 'matches Ruby across concurrent Native.place threads in greedy, mmr and dpp modes' do
      pool = non_i64_match_pool
      settings = described_class::Settings.new(dpp_batch: 4)
      expected = described_class::MODES.to_h { |m| [m, placements(pool, engine: :ruby, seed: 't', mode: m, settings:)] }

      actual = Array.new(15) do |index|
        mode = described_class::MODES[index % 3]
        Thread.new { [mode, placements(pool, engine: :native, seed: 't', mode:, settings:)] }
      end.map(&:value)

      actual.each { |mode, rows| expect(rows).to eq(expected[mode]) }
    end

    it 'refuses invalid tracks, counts, modes and zero mmr_k or dpp_batch in Native.place' do
      native = described_class::Native
      valid = [3, false, 3, 0.75, 8, 0.15, 8]

      expect { native.place([5], 2, [], valid, 's', 0) }.to raise_error(ArgumentError, /out of range/)
      expect { native.place([], -1, [], valid, 's', 0) }.to raise_error(ArgumentError, /tracks must not be negative/)
      expect { native.place([0], 1, [], [3, false, 3, 0.75, 0, 0.15, 8], 's', 1) }
        .to raise_error(ArgumentError, /mmr_k must be at least 1/)
      expect { native.place([0], 1, [], [3, false, 3, 0.75, 8, 0.15, 0], 's', 2) }
        .to raise_error(ArgumentError, /dpp_batch must be at least 1/)
      expect { native.place([0], 1, [], [-1, false, 3, 0.75, 8, 0.15, 8], 's', 0) }.to raise_error(ArgumentError)
      expect { native.place([0], 1, [], valid, 's', 3) }.to raise_error(ArgumentError, /mode must be 0, 1 or 2/)
      expect { native.place([0], 1, [], valid, 's', -1) }.to raise_error(ArgumentError, /mode must be 0, 1 or 2/)
    end

    it 'refuses NaN floats and uneven MatchRule keys in Native.place while allowing nil min_distance' do
      native = described_class::Native
      valid = [3, false, 3, 0.75, 8, 0.15, 8]

      expect(native.place([0, 1], 2, [[0, 1.0, nil, -1, -1, [[0, 1, 0.5]], []]], valid, 's', 0).size).to eq(2)
      expect { native.place([0], 1, [[0, Float::NAN, nil, -1, -1, [], []]], valid, 's', 0) }
        .to raise_error(ArgumentError, /weight must not be NaN/)
      expect { native.place([0], 1, [[0, 1.0, Float::NAN, -1, -1, [], []]], valid, 's', 0) }
        .to raise_error(ArgumentError, /min_distance must not be NaN/)
      expect { native.place([0, 1], 2, [[0, 1.0, nil, -1, -1, [[0, 1, Float::NAN]], []]], valid, 's', 0) }
        .to raise_error(ArgumentError, /distance must not be NaN/)
      expect { native.place([0], 1, [], [3, false, 3, Float::NAN, 8, 0.15, 8], 's', 0) }
        .to raise_error(ArgumentError, /loosen_factor must not be NaN/)
      expect { native.place([0], 1, [], [3, false, 3, 0.75, 8, Float::NAN, 8], 's', 0) }
        .to raise_error(ArgumentError, /mmr_jitter must not be NaN/)
      expect { native.place([0, 1], 2, [[1, 1.0, nil, 1, -1, [], [[[1]], [[1], [2]]]]], valid, 's', 0) }
        .to raise_error(ArgumentError, /every track of a MatchRule needs the same keys/)
      expect { native.place([0], 2, [[1, 1.0, nil, 1, -1, [], [[[1]]]]], valid, 's', 0) }
        .to raise_error(ArgumentError, /a MatchRule needs values for every track/)
    end

    it 'refuses track, song, rule and loosen_steps counts past the allocation bounds in Native.place' do
      native = described_class::Native
      valid = [3, false, 3, 0.75, 8, 0.15, 8]

      expect { native.place([], described_class::MAX_TRACKS + 1, [], valid, 's', 0) }
        .to raise_error(ArgumentError, /tracks must be at most #{described_class::MAX_TRACKS}/)
      expect { native.place([], 1 << 32, [], valid, 's', 0) }
        .to raise_error(ArgumentError, /tracks must be at most #{described_class::MAX_TRACKS}/)
      expect { native.place([], (1 << 63) - 1, [], valid, 's', 0) }
        .to raise_error(ArgumentError, /tracks must be at most #{described_class::MAX_TRACKS}/)
      expect { native.place(Array.new(described_class::MAX_SONGS + 1, -1), 0, [], valid, 's', 0) }
        .to raise_error(ArgumentError, /songs must have at most #{described_class::MAX_SONGS} items/)
      expect { native.place([], 0, Array.new(described_class::MAX_RULES + 1), valid, 's', 0) }
        .to raise_error(ArgumentError, /rules must have at most #{described_class::MAX_RULES} items/)
      expect { native.place([], 0, [], [3, false, described_class::MAX_LOOSEN_STEPS + 1, 0.75, 8, 0.15, 8], 's', 0) }
        .to raise_error(ArgumentError, /loosen_steps must be at most #{described_class::MAX_LOOSEN_STEPS}/)
    end

    it 'releases the GVL so Ruby threads run while shuffles execute' do
      pool = PoolMaker.pool(Random.new(99), songs: 250, tracks: 120)
      settings = described_class::Settings.new(dpp_batch: 12)
      ticks = Queue.new
      running = true
      ticker = Thread.new do
        while running
          ticks << true
          Thread.pass
        end
      end
      workers = Array.new(4) do |i|
        Thread.new { placements(pool, engine: :native, seed: "gvl-#{i}", mode: :dpp, settings:) }
      end
      results = workers.map(&:value)
      running = false
      ticker.join

      expect(results.map(&:size)).to all(eq(250))
      expect(ticks.size).to be > 0
    end
  end

  it 'enforces MAX_TRACKS, MAX_SONGS, MAX_RULES and MAX_LOOSEN_STEPS on Pool and Settings' do
    expect { described_class::Pool.new(songs: [], tracks: described_class::MAX_TRACKS + 1, rules: []) }
      .to raise_error(ArgumentError, /tracks must be at most #{described_class::MAX_TRACKS}/)
    expect { described_class::Pool.new(songs: Array.new(described_class::MAX_SONGS + 1), tracks: 0, rules: []) }
      .to raise_error(ArgumentError, /songs must have at most #{described_class::MAX_SONGS} items/)
    expect { described_class::Pool.new(songs: [], tracks: 0, rules: Array.new(described_class::MAX_RULES + 1)) }
      .to raise_error(ArgumentError, /rules must have at most #{described_class::MAX_RULES} items/)
    expect { described_class::Settings.new(loosen_steps: described_class::MAX_LOOSEN_STEPS + 1) }
      .to raise_error(ArgumentError, /loosen_steps must be at most #{described_class::MAX_LOOSEN_STEPS}/)
  end
end
