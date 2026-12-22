require 'test_helper'

class Offshoot::RegistryTest < Minitest::Test
  NETSH_OUTPUT = <<~TEXT.freeze

    Protocol tcp Port Exclusion Ranges

    Start Port    End Port
    ----------    --------
          5357        5357
         50000       50059     *
         62100       62199

    * - Administered port exclusions.

  TEXT

  def test_reads_reserved_ranges_without_administered_exclusions
    ranges = Offshoot::Registry.parse_reserved_ports(NETSH_OUTPUT)

    assert_equal [5357..5357, 62_100..62_199], ranges
  end

  def test_reads_windows_line_endings
    output = NETSH_OUTPUT.gsub("\n", "\r\n")

    assert_equal [5357..5357, 62_100..62_199], Offshoot::Registry.parse_reserved_ports(output)
  end

  def test_reads_no_ranges_from_nothing
    assert_empty Offshoot::Registry.parse_reserved_ports('')
  end

  def test_a_port_in_use_is_not_free
    server = TCPServer.new('127.0.0.1', 0)

    refute Offshoot::Registry.port_free?(server.addr[1])
  ensure
    server&.close
  end

  def test_gives_each_worktree_its_own_slot_and_keeps_it
    with_registry do |registry, roots, base|
      assert_equal 1, registry.register(roots[0], 'one_aaaaaa', [base])
      assert_equal 2, registry.register(roots[1], 'two_bbbbbb', [base])
      assert_equal 1, registry.register(roots[0], 'one_aaaaaa', [base])
    end
  end

  def test_skips_a_slot_whose_port_is_in_use
    with_registry do |registry, roots, base|
      server = TCPServer.new('127.0.0.1', base + 1)

      assert_equal 2, registry.register(roots[0], 'one_aaaaaa', [base])
    ensure
      server&.close
    end
  end

  def test_reuses_a_deleted_worktrees_slot
    with_registry do |registry, roots, base|
      registry.register(roots[0], 'one_aaaaaa', [base])
      FileUtils.rm_rf(roots[0])

      assert_equal 1, registry.register(roots[1], 'two_bbbbbb', [base])
      assert_equal({ roots[1] => 1 }, JSON.parse(File.read(File.join(File.dirname(roots[1]), 'offshoot.json')))['slots'])
    end
  end

  def test_remembers_a_deleted_worktrees_name_until_forgotten
    with_registry do |registry, roots, base|
      registry.register(roots[0], 'one_aaaaaa', [base])
      registry.register(roots[1], 'two_bbbbbb', [base])
      FileUtils.rm_rf(roots[0])

      assert_equal %w[one_aaaaaa two_bbbbbb], registry.names

      registry.forget(['one_aaaaaa'])

      assert_equal %w[two_bbbbbb], registry.names
    end
  end

  # A write replaces the file whole, so reading it is the only thing most
  # boots do.
  def test_writes_the_file_only_when_something_changes
    with_registry do |registry, roots, base|
      path = File.join(File.dirname(roots[0]), 'offshoot.json')
      registry.register(roots[0], 'one_aaaaaa', [base])
      first = File.stat(path).ino

      registry.register(roots[0], 'one_aaaaaa', [base])
      registry.names

      assert_equal first, File.stat(path).ino

      registry.register(roots[1], 'two_bbbbbb', [base])

      refute_equal first, File.stat(path).ino
      assert_equal %w[offshoot.json offshoot.json.lock one two], Dir.children(File.dirname(path)).sort
    end
  end

  private

  def with_registry
    Dir.mktmpdir do |dir|
      roots = %w[one two].map { |name| File.join(dir, name).tap { FileUtils.mkdir_p(it) } }
      yield Offshoot::Registry.new(File.join(dir, 'offshoot.json')), roots, free_base
    end
  end

  # A base with its next few ports free, so the tests don't depend on what
  # else the machine runs.
  def free_base
    (40_000..60_000).step(10).find do |base|
      (1..5).all? { |slot| Offshoot::Registry.port_free?(base + slot) }
    end
  end
end
