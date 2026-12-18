## How it works

1. **Vote** for the one language every entry is written in: the [poll](https://polls.genhttp.run/p/jb4uv7fqdp) closes on {{start}}.
2. **Build** the fastest HTCPCP server you can, {{dates}}.
3. **Open a pull request** any time until {{deadline}}, and push as often as you like.
4. **Final run** at {{deadline_time}} on {{deadline_day}}: every entry is benchmarked again, and the results are out on {{results}}.

## The test: HTCPCP

Your server is a coffee pot from [RFC 2324](https://www.rfc-editor.org/rfc/rfc2324), the April Fools' RFC that gave the web `418 I'm a teapot`. It brews what each request asks for, refuses what isn't on the menu, and `pot-0` is a teapot.

```http
BREW /pot-3 HTTP/1.1
Host: localhost:8080
Content-Type: message/coffeepot
Accept-Additions: Skim;q=0.5, Whisky, Vanilla;q=0.8
Content-Length: 5

start
```

```http
HTTP/1.1 200 OK
Content-Type: text/plain
Safe: no
Content-Length: 21

Whisky, Vanilla, Skim
```

## FAQ

### Can I use a framework?

Yes: your own parser, a library or a framework, anything in the poll's language.

### Do I have to show my code?

Not until the end. Send a compiled image pinned by digest, and make the source public by {{results}}.

### How is it ranked?

By requests per second in the final run, every entry on the same machine. Every right answer counts, the teapot's 418s and the 406s too.

### Never sent a pull request?

The [guide](/hackathon/guide/) goes from a fork to an open pull request. Stuck? Ask on [Discord](https://discord.gg/H84B5ZqDXR).
