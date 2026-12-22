# Offshoot

[![Gem Version](https://badge.fury.io/rb/offshoot.svg)](https://rubygems.org/gems/offshoot)
[![CI](https://github.com/jclusso/offshoot/actions/workflows/ci.yml/badge.svg)](https://github.com/jclusso/offshoot/actions/workflows/ci.yml)

Run several git worktrees of a Rails app at once. Each worktree gets:

- a copy of the main checkout's development database (PostgreSQL or MongoDB) and its `storage/` folder
- its own port, the same on every run
- its own Redis database, or its own copy of the Docker Compose services you choose
- its own session cookie, so signing in on one worktree doesn't sign you out of another
- the main checkout's `tmp/local_secret.txt`, if it has one, so encrypted data in the copied database stays readable

```sh
git worktree add .wt/checkout-fix
cd .wt/checkout-fix
bin/setup
# App URL: http://localhost:3001
```

The main checkout keeps its database names, port and cookie.

## Installation

Offshoot needs Ruby 4.0 and Rails 8.1, or later. The app has to be at the root of its repository.

```sh
bundle add offshoot --group "development, test"
bin/rails generate offshoot:install
```

The generator makes two changes, which you can also make by hand.

It adds the worktree suffix to your development and test database names in `config/database.yml` or `config/mongoid.yml`. The suffix is empty in the main checkout:

```yaml
development:
  <<: *default
  database: shop_development<%= ENV["OFFSHOOT_SUFFIX"] %>

test:
  <<: *default
  database: shop_test<%= ENV["OFFSHOOT_SUFFIX"] %>
```

And it starts your server through the `offshoot` command in `bin/dev`, in place of the line that sets `PORT`:

```sh
exec bundle exec offshoot foreman start -f Procfile.dev "$@"
```

`offshoot` sets the checkout up, then runs the command you give it with the worktree's port. It wraps the command because foreman reads `PORT` when it starts, which is before your app loads, and because the services and the data have to be ready before the server is. Foreman gives that port to the first process in `Procfile.dev`, so the web process has to come first, as it does in the one Rails generates.

`bin/setup` needs no change if it runs `db:prepare`, as the one Rails generates does: in a new worktree, `db:prepare` copies the main checkout's data first. An app without Active Record gets the step added:

```ruby
system! "bin/rails worktree:setup"
```

Keep the gem in the development and test groups. Production doesn't need it, since the database names only read an environment variable that is unset there. The gem does nothing outside development and test, and its tasks that copy or drop data only run in development.

## How it works

- **Every boot in development and test** sets the worktree's variables, links the main checkout's secret if it has one, starts any Compose service that isn't running and renames the session cookie. So `bin/rails console` and `bin/rails test` work in a worktree too.
- **`bin/dev`**, through the `offshoot` command, also takes another port if the worktree's is in use, and runs `worktree:setup` when a copy or a cleanup is due.
- **`bin/rails worktree:setup`**, which `db:prepare` also runs, copies the main checkout's data into a new worktree, once, and cleans up after deleted worktrees.

## Ports

The main checkout uses port 3000. Each worktree gets a slot number and uses 3000 plus its slot. Slots are kept in the repository's shared git directory, so every worktree sees the same assignments, and a deleted worktree's slot goes to the next new one. A slot is only given out when all of its ports are free. On WSL, ports Windows has reserved count as taken.

Slots are per repository, so worktrees of two apps can share a port. If a worktree's port is in use when `bin/dev` starts, it takes the next free one for that run.

`bin/rails server` on its own uses the worktree's port too, as long as `config/puma.rb` reads `PORT`, as the one Rails generates does. It doesn't look for another port when that one is in use, and with `-b` Rails takes the port from its own options, so add `-p` or start through `offshoot`.

A `PORT` you set yourself is kept.

## Data

A worktree gets its copy the first time `bin/setup` or `bin/dev` runs in it. `bin/rails worktree:clone` copies again, in place of what the worktree has.

- **PostgreSQL:** the primary development database is copied with `pg_dump` and `pg_restore`, which works while the main checkout's app is running. Then this branch's migrations run, the other databases, such as Solid Queue's, are created from their schemas, and `db/seeds.rb` runs, as it does whenever `db:prepare` creates a database. So seeds have to be safe to run on data that already has them. A database the worktree already has is kept, so data you built there by hand is safe until you run `worktree:clone`.
- **MongoDB:** the default client's development database is copied with `mongodump` and `mongorestore`. Then the collections and indexes this branch adds are created. MongoDB creates a database as soon as an app touches it, so the first copy replaces whatever the worktree's database holds.
- **SQLite:** databases in `storage/` come along with that folder.
- **Files:** the main checkout's `storage/` folder is copied, unless the worktree's already has files. On APFS, or a Linux filesystem with reflinks, the copy takes no extra space until a file changes.

A `DATABASE_URL` replaces the name in `config/database.yml`, suffix and all, so leave it unset in development and test. Offshoot refuses to copy when a worktree's database turns out to be the main checkout's.

Any other database starts empty. Test databases aren't copied, apart from SQLite ones in `storage/`: a worktree's tests create their own, named with the same suffix, one per parallel worker if you run them in parallel.

When a Compose service that Offshoot manages publishes the database's port, `pg_dump` or `mongodump` runs inside its container. Otherwise it runs on your machine, so you need the PostgreSQL or MongoDB client tools installed. The PostgreSQL tools have to be the server's major version. Every checkout has to share the database's service, since the copy is made inside one server.

## Redis

If your bundle includes `redis-client` or `redis`, a worktree gets `REDIS_URL` set to a Redis database of its own: `redis://localhost:6379/<slot>`. redis-rb, Sidekiq and Rails' Redis cache store all read `REDIS_URL` when given no URL, so jobs and cache entries stay in their worktree. The main checkout keeps database 0. Redis has databases 0 to 15 unless you raise its `databases` setting.

A `REDIS_URL` that's already set is kept, and an app that passes Redis an address of its own doesn't read it. A database number keeps keys apart, but not the channels Action Cable publishes on, and a new worktree can get the number of a deleted one along with the keys it left. For a Redis that is the worktree's alone, run one per worktree through Compose. So should an app that already splits Redis by database number, such as one database per parallel test worker. Then `REDIS_URL` points at the worktree's own Redis.

## Compose services

Offshoot only manages a compose file that has a top-level `x-offshoot` key, which Compose itself ignores. Every checkout shares the services that aren't listed under `worktree`, and `x-offshoot: {}` shares them all. Each worktree runs its own copy of the listed ones, in a compose project of its own:

```yaml
name: shop

x-offshoot:
  worktree: [redis]

services:
  postgres:
    image: postgres:18
    environment:
      POSTGRES_PASSWORD: postgres
    ports:
      - 127.0.0.1:5433:5432
  redis:
    image: redis:8
    ports:
      - 127.0.0.1:${REDIS_PORT:-6380}:6379
```

A worktree service must publish its port as `${VARIABLE:-default}`, and can only depend on other worktree services. In a worktree, Offshoot sets that variable to the default plus the worktree's slot, so read it in your config:

```ruby
Redis.new(port: ENV.fetch("REDIS_PORT", 6380))
```

Booting the app starts any service that isn't answering on its port. It leaves services alone when `CI` is set, since CI starts the ones it wants.

Running containers are never recreated, since other checkouts may be using them. When one no longer matches your compose file, `bin/dev` prints the command that applies the change.

## The session cookie

In a worktree, Offshoot adds the worktree's suffix to the session cookie's name. Browsers keep cookies per host, not per port, so without it every worktree on `localhost` would share one session.

Other cookies are shared between worktrees. If your app keeps sign-ins in a cookie of its own, as the Rails 8 authentication generator does, add the suffix to its name everywhere the app reads, writes and deletes it:

```ruby
def session_cookie
  "session_id#{ENV["OFFSHOOT_SUFFIX"]}"
end

cookies.signed[session_cookie]
cookies.signed.permanent[session_cookie] = { value: session.id, httponly: true, same_site: :lax }
cookies.delete(session_cookie)
```

## Cleaning up

`bin/dev` and `db:prepare` drop the development and test databases of worktrees that no longer exist, remove their compose projects along with their volumes, and run your `prune` steps. To do it by hand:

```sh
bin/rails worktree:prune
```

Offshoot records every worktree name it gives out, in the repository's shared git directory, and only drops data named after a recorded worktree that git no longer lists. A database the main checkout uses is never dropped.

## Variables

Offshoot sets these before your app reads its config.

| Variable | In a worktree | In the main checkout |
| --- | --- | --- |
| `OFFSHOOT_NAME` | The worktree's name, such as `checkout_fix_3f9a1c` | Not set |
| `OFFSHOOT_SUFFIX` | The name after an underscore: `_checkout_fix_3f9a1c` | An empty string |
| `PORT` | 3000 plus the worktree's slot | 3000 |
| `REDIS_URL` | The worktree's Redis, if your bundle has a Redis client | Left as it is |
| Compose port variables, such as `REDIS_PORT` | The default plus the worktree's slot | Left as they are |

`OFFSHOOT_SUFFIX` is always a string, so it can go straight into a name. `OFFSHOOT_NAME` is only set in a worktree, so `if ENV["OFFSHOOT_NAME"]` tells the two apart.

A worktree's name is its folder name in lowercase, with anything other than letters and digits turned into underscores and cut to 20 characters, followed by an underscore and 6 characters from a hash of its path. So a worktree that moves gets a new name and a new copy, and the data under its old name is cleaned up like a deleted worktree's.

## Your own steps

`config/offshoot.rb` adds steps for anything Offshoot doesn't cover. This one gives each worktree its own [Searchkick](https://github.com/ankane/searchkick) indexes:

```ruby
# config/initializers/searchkick.rb
Searchkick.index_suffix = ENV["OFFSHOOT_NAME"] if Rails.env.development?
```

```ruby
# config/offshoot.rb
Offshoot.configure do |config|
  # Runs in a worktree after its data is copied.
  config.after_copy do
    Rails.application.eager_load!
    Searchkick.models.each(&:reindex)
  end

  # Runs in worktree:prune. stale is true for the name of a deleted worktree.
  config.prune do |stale|
    Searchkick.client.cat.indices(format: "json").each do |index|
      name = index["index"]
      Searchkick.client.indices.delete(index: name) if stale.(name[/_development_(.+)_\d+\z/, 1])
    end
  end
end
```

A third hook, `config.export { |worktree| ... }`, runs in a worktree in every process, before the app reads its config. Use it to set environment variables of your own. Its `worktree` has `name`, `suffix`, `slot`, `port` and `path`.

Offshoot loads the file before the app boots, so use the app's classes only inside the blocks.

## Development

```sh
bin/setup              # install dependencies
bundle exec rake test  # run the tests
bundle exec rubocop    # lint
bin/console            # interactive prompt
```

The integration tests use a local PostgreSQL server and Docker, and skip the tests whose service isn't running.

### Cutting a release

Run `bundle exec rake "release:prepare[x.y.z]"` on an up to date `master` with a clean tree, then `git push --follow-tags`. It runs the tests and RuboCop, bumps `lib/offshoot/version.rb`, updates `Gemfile.lock`, commits, and tags `vx.y.z`. Pushing the tag triggers the release workflow, which publishes to RubyGems and creates the GitHub release.

## License

Available as open source under the [MIT License](https://opensource.org/licenses/MIT).
