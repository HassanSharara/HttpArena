import { existsSync, readFileSync } from "node:fs";
import os from "node:os";
import { createGrpcServer, proto } from "barejs/grpc";

const SumRequest = proto.message(
  {
    a: proto.int32(1),
    b: proto.int32(2),
  },
  "SumRequest",
);

const SumReply = proto.message(
  {
    result: proto.int32(1),
  },
  "SumReply",
);

function cpuCount(): number {
  try {
    const [quota, period] = readFileSync("/sys/fs/cgroup/cpu.max", "utf8")
      .trim()
      .split(" ");
    if (quota !== "max") {
      const limited = Math.floor(Number(quota) / Number(period));
      if (limited >= 1) return limited;
    }
  } catch {}
  return os.availableParallelism ? os.availableParallelism() : os.cpus().length;
}

function buildServer() {
  return createGrpcServer().service("benchmark.BenchmarkService", {
    GetSum: {
      request: SumRequest,
      response: SumReply,
      handler: (req) => ({ result: (req.a + req.b) | 0 }),
    },
  });
}

async function runWorker(): Promise<void> {
  const port = Number(process.env.PORT) || 8080;
  const tlsPort = Number(process.env.TLS_PORT) || 8443;
  const certPath = process.env.TLS_CERT || "/certs/server.crt";
  const keyPath = process.env.TLS_KEY || "/certs/server.key";

  await buildServer().listen(port, {
    host: "0.0.0.0",
    reusePort: true,
  });

  if (existsSync(certPath) && existsSync(keyPath)) {
    await buildServer().listen(tlsPort, {
      host: "0.0.0.0",
      reusePort: true,
      tls: {
        key: readFileSync(keyPath),
        cert: readFileSync(certPath),
      },
    });
  }
}

if (process.env.BARE_WORKER === "1") {
  await runWorker();
} else {
  const override = Number.parseInt(process.env.BARE_WORKERS ?? "", 10);
  const workers =
    Number.isFinite(override) && override >= 1 ? override : cpuCount();
  const children = Array.from({ length: workers }, () =>
    Bun.spawn(["bun", import.meta.path], {
      env: { ...process.env, BARE_WORKER: "1" },
      stdout: "inherit",
      stderr: "inherit",
    }),
  );

  const shutdown = () => {
    for (const child of children) {
      try {
        child.kill();
      } catch {}
    }
    process.exit(0);
  };

  process.on("SIGINT", shutdown);
  process.on("SIGTERM", shutdown);
}
