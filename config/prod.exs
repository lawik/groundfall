import Config

# The service's own lines (sessions, connections, relayed requests) are
# at info; below that is every SQL query.
config :logger, level: :info
