require_relative 'lib/offshoot/version'

Gem::Specification.new do |spec|
  spec.name = 'offshoot'
  spec.version = Offshoot::VERSION
  spec.authors = ['Jarrett Lusso']
  spec.email = ['jclusso@gmail.com']

  spec.summary = 'Gives each git worktree of a Rails app its own databases, ports and services.'
  spec.description = "Every git worktree of a Rails app gets a copy of the main checkout's " \
                     'development data, its own port and its own copy of the services you choose, ' \
                     'so several can run at once.'
  spec.homepage = 'https://github.com/jclusso/offshoot'
  spec.license = 'MIT'
  spec.required_ruby_version = '>= 4.0'

  spec.metadata = {
    'allowed_push_host' => 'https://rubygems.org',
    'homepage_uri' => spec.homepage,
    'source_code_uri' => spec.homepage,
    'documentation_uri' => spec.homepage,
    'changelog_uri' => "#{spec.homepage}/releases",
    'bug_tracker_uri' => "#{spec.homepage}/issues",
    'rubygems_mfa_required' => 'true'
  }

  spec.files = Dir['exe/*', 'lib/**/*', 'LICENSE.txt', 'README.md']
  spec.bindir = 'exe'
  spec.executables = ['offshoot']
  spec.require_paths = ['lib']

  spec.add_dependency 'railties', '>= 8.1'
end
