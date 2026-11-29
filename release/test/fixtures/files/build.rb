# The build of the integration test of release-files.yml: the file app-<build>.bin in
# OUTPUT_DIRECTORY. The file gives the version, the build and the platform of the runner. The test
# runs on the Linux runners of GitHub, with their Ruby 3.2.
require "fileutils"

build = ENV.fetch("BUILD")
output_directory = ENV.fetch("OUTPUT_DIRECTORY")
FileUtils.mkdir_p(output_directory)
File.write(File.join(output_directory, "app-#{build}.bin"), "app #{ENV.fetch("VERSION")}, build #{build}, #{RUBY_PLATFORM}\n")
puts "Wrote app-#{build}.bin."
