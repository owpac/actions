# A minimal web server for the integration test of release-docker.yml. It answers GET /up with 200
# on the port 3000, as a Rails app, and each other request with 404.
#
# If DATABASE_URL is set, the server first makes sure that a PostgreSQL server answers at the host
# and the port of this URL. The server sends an SSLRequest, and a PostgreSQL server answers S or
# N. With no correct answer, the server stops with an error: the start test then fails.
require "io/wait"
require "socket"
require "uri"

PORT = 3000
TIMEOUT_SECONDS = 5
# The SSLRequest of the PostgreSQL protocol: the length of the message (8), then the code 80877103.
SSL_REQUEST = [ 8, 80_877_103 ].pack("NN")

# Stops the server if no PostgreSQL server answers at the host and the port of url.
def check_database(url)
  uri = URI(url)
  address = "#{uri.host}:#{uri.port || 5432}"
  answer = Socket.tcp(uri.host, uri.port || 5432, connect_timeout: TIMEOUT_SECONDS) do |socket|
    socket.write(SSL_REQUEST)
    socket.wait_readable(TIMEOUT_SECONDS) ? socket.read(1) : nil
  end
  abort "No PostgreSQL server at #{address}: the answer is #{answer.inspect}." unless [ "S", "N" ].include?(answer)
  puts "A PostgreSQL server answers at #{address}."
rescue SystemCallError, SocketError, IOError => error
  abort "No PostgreSQL server at #{address}: #{error.message}"
end

# Reads the request of a client, then sends the answer.
def answer(client)
  request_line = client.gets.to_s
  loop do
    line = client.gets
    break if line.nil? || line == "\r\n"
  end
  status, body = request_line.start_with?("GET /up ") ? [ "200 OK", "up" ] : [ "404 Not Found", "not found" ]
  client.write("HTTP/1.1 #{status}\r\nContent-Type: text/plain\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
rescue SystemCallError, IOError => error
  warn "The request stopped: #{error.message}"
ensure
  client.close
end

$stdout.sync = true
check_database(ENV["DATABASE_URL"]) if ENV["DATABASE_URL"]
server = TCPServer.new("0.0.0.0", PORT)
puts "The server answers on the port #{PORT}."
loop { answer(server.accept) }
