module Arena
  module Actions
    class Echo < Arena::Action
      def handle(request, response)
        response.headers["Content-Type"] = "application/octet-stream"
        response.body = request.body&.read.to_s
      end
    end
  end
end
