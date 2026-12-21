# Offshoot

Run several git worktrees of a Rails app at once. Each worktree gets:

- a copy of the main checkout's development database (PostgreSQL or MongoDB) and its `storage/` folder
- its own port, kept the same between runs
- its own Redis database, or its own copy of the Docker Compose services you choose
- its own session cookie, so signing in on one worktree doesn't sign you out of another
- the main checkout's `tmp/local_secret.txt`, so encrypted data in the copied database stays readable

The main checkout runs exactly as it did before.

```sh
git worktree add .wt/checkout-fix
cd .wt/checkout-fix
bin/setup
# App URL: http://localhost:3001
```

## Requirements

- Ruby 4.0 or later and Rails 8.1 or later
- git
- For the data copy: PostgreSQL with Active Record, or MongoDB with Mongoid. SQLite databases in `storage/` are copied with that folder. Any other database starts empty.
- Docker Compose, only if you want Offshoot to start your services

## Installation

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

`offshoot` sets the checkout up, then runs the command you give it with the worktree's port and other variables. It wraps the command because foreman gives each process a port of its own unless `PORT` is set before it starts, and because the services and the data copy have to be ready before the server is.

`bin/setup` needs no change if it runs `db:prepare`, as the one Rails generates does: in a new worktree, `db:prepare` copies the main checkout's data first. An app without Active Record gets the step added:

```ruby
system! "bin/rails worktree:setup"
```

### Development and test only

Keep the gem in the development and test groups. Nothing your app runs in production refers to it: the database names read an environment variable that is unset there. If the gem is loaded anywhere else anyway, it does nothing. It only acts when `RAILS_ENV` is `development` or `test`, and its tasks that copy or drop data only run in development.

## What runs when

- **Every boot in development and test**, however the app was started: sets the worktree's variables, links the main checkout's secret, starts any Compose service that isn't running and renames the session cookie.
- **`bin/dev`**, through the `offshoot` command: the same, plus it takes another port if the worktree's is in use, warns when a Compose service no longer matches your compose file, and runs `worktree:setup` when a copy or a cleanup is due.
- **`worktree:setup`**, which `db:prepare` also runs: copies the main checkout's data into a new worktree, once, and cleans up after deleted worktrees. It does nothing in the test environment.

## Commands

| Command | What it does |
| --- | --- |
| `bundle exec offshoot <command>` | Sets the checkout up, then runs the command. Without a command it only sets up. |
| `bin/rails worktree:setup` | Copies the main checkout's data into a new worktree, once, and cleans up after deleted worktrees. |
| `bin/rails worktree:clone` | Copies the main checkout's data again, in place of what the worktree has. |
| `bin/rails worktree:prune` | Drops the data of deleted worktrees. |
| `bin/rails generate offshoot:install` | Makes the changes under Installation. |

## Variables

Offshoot sets these before your app reads its config, so `database.yml`, `mongoid.yml` and initializers can use them.

| Variable | In a worktree | In the main checkout |
| --- | --- | --- |
| `OFFSHOOT_NAME` | The worktree's name, such as `checkout_fix_3f9a1c` | Unset |
| `OFFSHOOT_SUFFIX` | The name after an underscore: `_checkout_fix_3f9a1c` | Empty |
| `PORT` | 3000 plus the worktree's slot | 3000 |
| `REDIS_URL` | The worktree's Redis, if your bundle has a Redis client | Not set |
| Compose port variables, such as `REDIS_PORT` | The default plus the worktree's slot | Not set |

A `PORT`, `REDIS_URL` or Compose port variable that's already set is kept.

A worktree's name is its folder name, lowercased, with anything but letters and digits turned into underscores and cut to 20 characters, followed by 6 characters from a hash of its path. Two worktrees with similar folder names get different names, and a worktree that moves gets a new name and a new copy.

## Ports

The main checkout uses port 3000. Each worktree gets a slot number and uses 3000 plus its slot. Slots are kept in the repository's shared git directory, so every worktree sees the same assignments, and a deleted worktree's slot goes to the next new one. A slot is only given out when all of its ports are free. On WSL, ports Windows has reserved count as taken.

Slots are per repository, so worktrees of two apps can share a port. If a worktree's port is in use when `bin/dev` starts, it takes the next free one for that run.

`bin/rails server` on its own uses the worktree's port too, as long as `config/puma.rb` reads `PORT`, as the one Rails generates does. It doesn't look for another port when that one is in use.

A `PORT` you set yourself is kept.

## Redis

If your bundle includes `redis-client` or `redis`, a worktree gets `REDIS_URL` set to a Redis database of its own: `redis://localhost:6379/<slot>`. redis-rb, Sidekiq, Rails' Redis cache store and the `cable.yml` Rails generates all read `REDIS_URL` when given no URL, so jobs, cache entries and Action Cable messages stay in their worktree. The main checkout keeps database 0. Redis has databases 0 to 15 unless you raise its `databases` setting.

A `REDIS_URL` that's already set is kept, and an app that passes Redis an address of its own doesn't read it. Apps that already split Redis by database number, such as one database per parallel test worker, should run a Redis per worktree through Compose instead, so every worktree has all the numbers. Then `REDIS_URL` points at the worktree's own Redis.

## Compose services

Offshoot only manages a compose file that has a top-level `x-offshoot` key. Compose ignores keys that start with `x-`. Every checkout shares the services that aren't listed under `worktree`, and `x-offshoot: {}` shares them all. Each worktree runs its own copy of the listed ones, in a compose project of its own, named after the shared project and the worktree:

```yaml
name: shop

x-offshoot:
  worktree: [redis]

services:
  postgres:
    image: postgres:18
    ports:
      - 127.0.0.1:5433:5432
  redis:
    image: redis:8
    ports:
      - 127.0.0.1:${REDIS_PORT:-6380}:6379
```

A worktree service must publish its port as `${VARIABLE:-default}`. In a worktree, Offshoot sets that variable to the default plus the worktree's slot, so read it in your config:

```ruby
Redis.new(port: ENV.fetch("REDIS_PORT", 6380))
```

Booting the app in development or test starts any service that isn't answering on its port, so `bin/rails test` works in a new worktree. It leaves services alone when `CI` is set, since CI starts the ones it wants.

Containers that are running are never recreated, since other checkouts may be using them. When one no longer matches your compose file, `bin/dev` prints the command that applies the change.

When the database's port is published by a compose service, Offshoot runs `pg_dump` or `mongodump` inside that service's container. Otherwise it runs them on your machine, so install the PostgreSQL or MongoDB client tools.

## Copying data

A worktree gets its copy the first time `bin/dev` or `db:prepare` runs in it. `bin/rails worktree:clone` copies again, in place of what the worktree has.

- **PostgreSQL:** the primary development database is copied with `pg_dump` and `pg_restore`, which works while the main checkout's app is running. Then `db:prepare` runs this branch's migrations and creates the other databases empty, such as Solid Queue's. A database the worktree already has is kept, so data you built there by hand is safe until you run `worktree:clone`.
- **MongoDB:** the default client's development database is copied with `mongodump` and `mongorestore`. Then every model's collections and indexes are created, for the ones this branch adds.
- **Files:** the main checkout's `storage/` folder is copied, unless the worktree's already has files. On APFS, or a Linux filesystem with reflinks, the copy takes no extra space until a file changes.

Test databases aren't copied. A worktree's tests create their own, named with the same suffix, one per parallel worker if you run them in parallel.

A database copy that fails is dropped, so it can't pass for a finished one, and an unfinished copy runs again the next time.

## The session cookie

In a worktree, Offshoot adds the worktree's suffix to the session cookie's name. Browsers keep cookies per host, not per port, so without it every worktree on `localhost` would share one session.

Other cookies are shared between worktrees. If your app keeps sign-ins in a cookie of its own, as the Rails 8 authentication generator does, add the suffix yourself:

```ruby
cookies.signed.permanent["session_id#{ENV["OFFSHOOT_SUFFIX"]}"] = { value: session.id, httponly: true, same_site: :lax }
```

## Cleaning up

`bin/dev` and `db:prepare` drop the development and test databases of worktrees that no longer exist, remove their compose projects along with their volumes, and run your `prune` steps. To do it by hand:

```sh
bin/rails worktree:prune
```

Offshoot records every worktree name it gives out, in the repository's shared git directory, and only drops data named after a recorded worktree that git no longer lists. A database Offshoot didn't create is never dropped, whatever it's called.

## Your own steps

Offshoot handles what most Rails apps need. `config/offshoot.rb` adds steps for anything else, such as a search index per worktree:

```ruby
Offshoot.configure do |config|
  # Runs in a worktree in every process, before the app reads its config.
  config.export do |worktree|
    ENV["SEARCH_INDEX_PREFIX"] = "shop_#{worktree.name}"
  end

  # Runs in a worktree after its data is copied.
  config.after_copy do
    Product.reindex
  end

  # Runs in worktree:prune. stale is true for the name of a deleted worktree.
  config.prune do |stale|
    SearchIndex.names.each do |index|
      SearchIndex.delete(index) if stale.(index[/\Ashop_(.+)_products\z/, 1])
    end
  end
end
```

Offshoot loads the file before the app boots, so use the app's classes only inside the blocks. A hook's `worktree` has `name`, `suffix`, `slot`, `port` and `path`. In the main checkout only `prune` runs, since nothing there needs changing.

`ENV["OFFSHOOT_NAME"]` is the worktree's name, for naming anything else per worktree. It's unset in the main checkout.

## Development

```sh
bundle install
bundle exec rake test
```

The integration tests boot small Rails apps in real worktrees. They use a local PostgreSQL server and Docker, and skip the tests whose service isn't running. `bundle exec rake` runs the tests and RuboCop.

### Cutting a release

Run `bundle exec rake "release:prepare[x.y.z]"` on an up to date `master` with a clean tree, then `git push --follow-tags`. It runs the tests and RuboCop, sets the version in `lib/offshoot/version.rb`, updates `Gemfile.lock`, commits, and tags `vx.y.z`. Pushing the tag triggers the release workflow, which publishes to RubyGems and creates the GitHub release.

## License

MIT
