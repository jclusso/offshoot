require 'test_helper'
require 'open3'

class Offshoot::CommandTest < Minitest::Test
  LIB = File.expand_path('../../lib', __dir__)
  EXE = File.expand_path('../../exe/offshoot', __dir__)
  PRINT = ['ruby', '-e', 'puts ENV.values_at("PORT", "OFFSHOOT_SUFFIX").inspect'].freeze

  def test_runs_a_command_on_the_main_checkouts_port
    with_repository do |main, _|
      output, status = offshoot(main, *PRINT)

      assert_predicate status, :success?, output
      assert_includes output, 'App URL: http://localhost:3000'
      assert_includes output, '["3000", ""]'
    end
  end

  def test_runs_a_command_with_a_worktrees_variables
    with_repository do |_, worktree|
      name = Offshoot::Git.name_for(worktree)
      # As if its data were already copied.
      FileUtils.touch(File.join(Offshoot::Git.gitdir(worktree), "offshoot_copied_#{name}"))

      output, status = offshoot(worktree, *PRINT)

      assert_predicate status, :success?, output
      port = output[/App URL: http:\/\/localhost:(\d+)/, 1]
      assert_operator port.to_i, :>, 3000
      assert_includes output, %(["#{port}", "_#{name}"])
    end
  end

  def test_takes_the_next_port_when_a_worktrees_own_is_in_use
    with_repository do |_, worktree|
      name = Offshoot::Git.name_for(worktree)
      FileUtils.touch(File.join(Offshoot::Git.gitdir(worktree), "offshoot_copied_#{name}"))
      first, = offshoot(worktree, *PRINT)
      port = first[/localhost:(\d+)/, 1].to_i
      server = TCPServer.new('127.0.0.1', port)

      output, status = offshoot(worktree, *PRINT)

      assert_predicate status, :success?, output
      taken = output[/localhost:(\d+)/, 1]
      assert_operator taken.to_i, :>, port
      assert_includes output, %(["#{taken}", "_#{name}"])
    ensure
      server&.close
    end
  end

  def test_refuses_to_run_in_production
    with_repository do |main, _|
      output, status = offshoot(main, *PRINT, env: { 'RAILS_ENV' => 'production' })

      refute status.success?
      assert_includes output, 'only runs in development and test'
      refute_includes output, 'App URL'
    end
  end

  private

  def offshoot(root, *command, env: {})
    clean = { 'PORT' => nil, 'RAILS_ENV' => nil, 'RACK_ENV' => nil, 'BUNDLE_GEMFILE' => nil, 'RUBYOPT' => nil }
    Open3.capture2e(clean.merge(env), 'ruby', "-I#{LIB}", EXE, *command, chdir: root)
  end
end
