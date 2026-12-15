// Sends one A query to the local stub (127.0.0.1:53) and prints the response code, the answer count and the time.
// rcode 0 = answered, 3 = blocked (NXDOMAIN), 2 = SERVFAIL (the stub refused or failed).
import dgram from 'node:dgram';
import dnsPacket from 'dns-packet';

const RCODES = ['NOERROR', 'FORMERR', 'SERVFAIL', 'NXDOMAIN', 'NOTIMP', 'REFUSED'];
const name = process.argv[2];
const timeoutMs = Number(process.argv[3] ?? 4000);
if (!name) {
  console.error('usage: node scripts/dns-probe.mjs NAME [TIMEOUT_MS]');
  process.exit(64);
}

const sock = dgram.createSocket('udp4');
const started = Date.now();
const timer = setTimeout(() => {
  console.log(`no answer within ${timeoutMs} ms`);
  sock.close();
  process.exit(1);
}, timeoutMs);
sock.on('message', (msg) => {
  clearTimeout(timer);
  const rcode = msg[3] & 0x0f;
  const answers = dnsPacket.decode(msg).answers?.length ?? 0;
  console.log(`rcode=${rcode} (${RCODES[rcode] ?? '?'}) answers=${answers} ${Date.now() - started} ms`);
  sock.close();
  process.exit(0);
});
const query = dnsPacket.encode({ type: 'query', id: 0x4242, flags: dnsPacket.RECURSION_DESIRED, questions: [{ type: 'A', name }] });
sock.send(query, 53, '127.0.0.1');
