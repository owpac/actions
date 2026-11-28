# A minimal image for the integration test of release-docker.yml (test.yml): a web server that
# answers GET /up on the port 3000, as a Rails app.
FROM ruby:4.0-alpine

WORKDIR /app
COPY server.rb .
USER 1000:1000
EXPOSE 3000
CMD ["ruby", "server.rb"]
