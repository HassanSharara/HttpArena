require "hanami/boot"
require "rack"

use Rack::Deflater
run Hanami.app
