require 'test_helper'

class Offshoot::ComposeTest < Minitest::Test
  COMPOSE = <<~YAML.freeze
    name: shop

    x-offshoot:
      worktree: [redis]

    services:
      mongo:
        image: mongo
        ports:
          - 127.0.0.1:27217:27017
      redis:
        image: redis
        ports:
          - 127.0.0.1:${REDIS_PORT:-6679}:6379
      search:
        image: search
        ports:
          - published: "9201"
            target: 9200
  YAML

  def test_ignores_a_compose_file_without_x_offshoot
    with_compose("services:\n  app:\n    image: app\n    ports: ['${PORT:-3000}:3000']\n") do |root|
      assert_nil Offshoot::Compose.load(root, root)
    end
  end

  def test_ignores_an_app_without_a_compose_file
    Dir.mktmpdir do |root|
      assert_nil Offshoot::Compose.load(root, root)
    end
  end

  def test_reads_the_worktree_services_ports
    with_compose(COMPOSE) do |root|
      compose = Offshoot::Compose.load(root, root)

      assert_equal ['redis'], compose.worktree_services
      assert_equal({ 'REDIS_PORT' => 6679 }, compose.worktree_ports)
      assert_equal 'shop', compose.project
      assert_equal 'shop_feature_abc123', compose.worktree_project('feature_abc123')
    end
  end

  def test_names_the_project_after_the_main_checkout
    with_compose(COMPOSE.sub("name: shop\n", '')) do |root|
      compose = Offshoot::Compose.load(root, '/projects/My.Shop')

      assert_equal 'myshop', compose.project
    end
  end

  def test_finds_the_service_publishing_a_port
    with_compose(COMPOSE) do |root|
      compose = Offshoot::Compose.load(root, root)

      assert_equal ['mongo', 27_017], compose.service_on(27_217)
      assert_equal ['search', 9200], compose.service_on(9201)
      assert_nil compose.service_on(5432)
    end
  end

  def test_finds_a_worktree_service_on_its_own_port
    with_compose(COMPOSE) do |root|
      compose = Offshoot::Compose.load(root, root)

      with_env('REDIS_PORT' => '6681') do
        assert_equal ['redis', 6379], compose.service_on(6681)
      end
    end
  end

  def test_requires_a_variable_port_for_a_worktree_service
    with_compose(COMPOSE.sub('${REDIS_PORT:-6679}', '6679')) do |root|
      error = assert_raises(Offshoot::Error) { Offshoot::Compose.load(root, root).worktree_ports }

      assert_match '${VARIABLE:-port}', error.message
    end
  end

  def test_requires_worktree_services_to_exist
    with_compose(COMPOSE.sub('[redis]', '[cache]')) do |root|
      error = assert_raises(Offshoot::Error) { Offshoot::Compose.load(root, root).worktree_ports }

      assert_match 'cache', error.message
    end
  end

  def test_reads_a_compose_file_that_holds_a_date
    with_compose("x-offshoot: {}\nx-updated: 2026-01-01\nservices: {}\n") do |root|
      assert Offshoot::Compose.load(root, root)
    end
  end

  def test_ignores_a_file_it_cannot_read_that_has_not_opted_in
    with_compose("services:\n  app: !ruby/object:Object {}\n") do |root|
      assert_nil Offshoot::Compose.load(root, root)
    end
  end

  def test_reports_an_opted_in_file_it_cannot_read
    with_compose("x-offshoot: {}\nservices:\n  app: !ruby/object:Object {}\n") do |root|
      error = assert_raises(Offshoot::Error) { Offshoot::Compose.load(root, root) }

      assert_match 'Could not read', error.message
    end
  end

  private

  def with_compose(content)
    Dir.mktmpdir do |root|
      File.write(File.join(root, 'compose.yaml'), content)
      yield root
    end
  end
end
