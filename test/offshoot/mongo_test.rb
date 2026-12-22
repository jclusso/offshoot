require 'test_helper'
require 'mongo'

class Offshoot::MongoTest < Minitest::Test
  def test_reads_a_clients_database_as_mongoid_resolves_it
    mongo = Offshoot::Mongo.new

    assert_equal 'shop', mongo.send(:database, 'database' => 'shop', 'hosts' => ['localhost:27017'])
    assert_equal 'shop', mongo.send(:database, 'uri' => 'mongodb://localhost:27017/shop')
    assert_equal 'shop', mongo.send(:database, 'uri' => 'mongodb://localhost:27017/other', 'options' => { 'database' => 'shop' })
  end
end
