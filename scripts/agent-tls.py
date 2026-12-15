"""Terminate TLS with HTTP/2 ALPN for the disposable server's local gRPC socket."""

import asyncio
import ssl
import sys


async def relay(reader, writer):
    while data := await reader.read(65536):
        writer.write(data)
        await writer.drain()


async def connect(client, downstream):
    upstream = None
    try:
        server, upstream = await asyncio.open_connection("127.0.0.1", int(sys.argv[1]))
        tasks = [asyncio.create_task(relay(client, upstream)),
                 asyncio.create_task(relay(server, downstream))]
        _, pending = await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
        for task in pending:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)
    finally:
        downstream.close()
        if upstream:
            upstream.close()


async def main():
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain("server.crt", "server.key")
    context.set_alpn_protocols(["h2"])
    server = await asyncio.start_server(connect, "127.0.0.1", 0, ssl=context)
    print(server.sockets[0].getsockname()[1], flush=True)
    await server.serve_forever()


asyncio.run(main())
