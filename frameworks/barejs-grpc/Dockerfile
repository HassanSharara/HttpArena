FROM oven/bun:1.5.0

WORKDIR /app
COPY package.json .
RUN bun install --production
COPY server.ts ./

ENV NODE_ENV=production
EXPOSE 8080 8443
CMD ["bun", "server.ts"]
