# matrix — the homerun2 LED matrix

A Raspberry Pi 3B+ driving a 64x64 HUB75 RGB matrix through an Adafruit HAT.
It runs [homerun2-led-catcher](https://github.com/stuttgart-things/homerun2-led-catcher)
natively under systemd, in `full` mode: it consumes the `messages` and `ambient` streams from
homerun2-dev's Redis (`192.168.10.179:6379`, consumer group
`homerun2-led-matrix`), and the panel can still be driven over HTTP
(`/display`). The same port serves the **demo UI**, a simulator of the panel
with a Panel control form. Between displays the panel shows a clock. Until
2026-09-28 it ran `standalone`, with no Redis at all.

There is no Kubernetes on the Pi. Everything here is one Ansible play, a DNS
record on the DD-WRT and a certificate from the OpenBao PKI on `platform`.

| | |
|---|---|
| Demo UI and API | **https://matrix.sthings.lab/matrix/** (Caddy on 443, 80 redirects; `/` redirects to `/matrix/`) |
| In the portal | https://portal.homerun2-dev.sthings.lab/ui/matrix, through http://matrix.sthings.lab:8080 |
| Direct, plain HTTP | http://192.168.10.120:8080/matrix/ |
| Health | https://matrix.sthings.lab/healthz, which reports the installed version and commit |
| Board | Raspberry Pi 3 Model B Plus Rev 1.3, Raspberry Pi OS Trixie (64-bit) |
| wlan0 | `192.168.10.120`, MAC `b8:27:eb:d9:33:db`, static lease, the address used everywhere |
| eth0 | `192.168.10.107`, MAC `b8:27:eb:8c:66:8e`, dynamic; when cabled, the default route |
| Login | `sthings`, password auth |
| Service | `led-catcher.service` (the catcher), `caddy.service` (TLS) |

```
browser ──https──► caddy :443 ──http──► led-catcher 127.0.0.1:8080 ──► panel
            (cert from OpenBao PKI)          │
                                             └─ also :8080 on the LAN, plain HTTP
```

## DNS and DHCP on the DD-WRT

The name is a `host-record` in dnsmasq (forward and PTR, no wildcard, see
[`docs/install.md`](../../docs/install.md#dnsmasq-dns-for-sthingslab)), and the
wlan0 address is pinned with a static lease so the record stays true.

Set on 2026-09-21:

| nvram | added |
|---|---|
| `dnsmasq_options` | `host-record=matrix.sthings.lab,192.168.10.120` |
| `static_leases` | `B8:27:EB:D9:33:DB=matrix=192.168.10.120=` (`static_leasenum` 5 → 6) |

DD-WRT renders them into `/tmp/dnsmasq.conf` as
`host-record=matrix.sthings.lab,192.168.10.120` and
`dhcp-host=B8:27:EB:D9:33:DB,matrix,192.168.10.120,infinite`.

By hand in the web UI: *Services → Services → Dnsmasq → Additional Options*
for the record, and *Services → Services → DHCP Server → Static Leases* for the
lease. Over SSH, as it was done (idempotent: it adds nothing that is already
there):

```bash
ssh root@192.168.10.1 '
REC="host-record=matrix.sthings.lab,192.168.10.120"
LEASE="B8:27:EB:D9:33:DB=matrix=192.168.10.120="
opts="$(nvram get dnsmasq_options)"
case "$opts" in *"$REC"*) ;; *) nvram set dnsmasq_options="$opts
$REC";; esac
leases="$(nvram get static_leases)"
case "$leases" in *"B8:27:EB:D9:33:DB"*) ;; *)
  nvram set static_leases="${leases% } $LEASE"
  nvram set static_leasenum=$(( $(nvram get static_leasenum) + 1 ));; esac
nvram commit
stopservice dnsmasq && startservice dnsmasq'
```

Take a copy of both values first (`nvram get dnsmasq_options`, `nvram get
static_leases`). `nvram set` replaces a value whole, so a typo in the shell
quoting loses every other record. The stop/start is the second of the reload
commands Clusterbook tries (`internal/ddwrt.go`); `restart_dnsmasq` does not
exist on this build (r62374).

Check against the router itself, since a client's resolver may still cache the
earlier NXDOMAIN:

```bash
dig +short @192.168.10.1 matrix.sthings.lab        # 192.168.10.120
dig +short @192.168.10.1 -x 192.168.10.120         # matrix.sthings.lab.
```

`host-record` rather than `address=/…/`: the latter is a wildcard that also
answers for every name under `matrix.sthings.lab`, and has no PTR.

## The certificate

Issued by the OpenBao PKI on `platform` (`https://openbao.platform.sthings.lab`),
mount `pki`, role `sthings-lab`: subdomains of `sthings.lab`, IP SANs allowed,
at most a year. The play asks for 90 days (`led_tls_ttl`), and re-issues when
fewer than 30 are left (`led_tls_renew_days`), when the file is missing, or when
it names another host. **Renewing is re-running the play.** A run in the last 30
days before expiry issues a new certificate; any other run leaves it alone.

| | |
|---|---|
| Subject | `CN=matrix.sthings.lab` |
| SAN | `DNS:matrix.sthings.lab`, `IP:192.168.10.120` |
| Issuer | `C=DE, O=sva, CN=sthings.lab` |
| On the Pi | `/etc/caddy/tls/matrix.sthings.lab.crt` (with the issuing CA), `.key` (`0640 root:caddy`) |
| First issued | 2026-09-21, valid until 2026-12-20 |

The token is only needed when a certificate has to be issued. It is read on the
controller (`VAULT_TOKEN`) and only ever passed as a `no_log` task argument; the
Pi never stores it. A token with only the `pki-issue` policy is enough, and a
short-lived one is better than the root token:

```bash
export VAULT_ADDR=https://openbao.platform.sthings.lab
# from a token that may create tokens: 1 h, pki-issue only, no default policy
VAULT_TOKEN=$(curl -s -X POST -H "X-Vault-Token: $(cat ~/.vaulttoken)" \
  -d '{"policies":["pki-issue"],"ttl":"1h","display_name":"matrix-tls","no_default_policy":true}' \
  $VAULT_ADDR/v1/auth/token/create | jq -r .auth.client_token)
```

Browsers need the `sthings.lab` CA to trust the certificate. Images built from
`packer/` have it already. On a Mac, import it once into the keychain:

```bash
curl -sk https://openbao.platform.sthings.lab/v1/pki/ca/pem -o sthings-lab-ca.pem
sudo security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain sthings-lab-ca.pem
```

## Deploy: the play, through Dagger

[`sthings.container.homerun2_led_catcher_pi`](https://github.com/stuttgart-things/ansible/blob/main/collections/container/homerun2_led_catcher_pi.yaml)
does the whole install: boot config, the matrix library, the catcher in a venv,
the unit, and with `led_tls_hostname` the certificate and Caddy. A second run
changes nothing. The
[`ansible` module](https://github.com/stuttgart-things/dagger/tree/main/ansible) of
`stuttgart-things/dagger` runs it in a container, so no local Ansible is needed.
Run from this directory:

```bash
cd hosts/matrix

# credentials only in the environment; the module passes them as Dagger secrets
export SSH_USER=sthings SSH_PASSWORD='…'
# sudo on the Pi (ansible_become_password below)
export ANSIBLE_PASSWORD='…'
# the bearer token for POST /display. On a Pi that already runs the catcher,
# reuse the one in /etc/default/led-catcher: the play writes this value there,
# and a new one locks out everything that still sends the old one.
export LED_API_TOKEN='…'
# homerun2-dev's Redis password
export REDIS_PASSWORD=$(KUBECONFIG=~/.kube/homerun2-dev kubectl -n homerun2 \
  get secret redis-stack-auth -o jsonpath='{.data.redis-password}' | base64 -d)
# only needed when the certificate must be (re)issued; see below
export VAULT_TOKEN="${VAULT_TOKEN:-}"
umask 077
printf 'LED_API_TOKEN=%s\nVAULT_TOKEN=%s\nREDIS_PASSWORD=%s\n' "$LED_API_TOKEN" "$VAULT_TOKEN" "$REDIS_PASSWORD" > ansible.env

dagger -m github.com/stuttgart-things/dagger/ansible@v1.0.0 call execute \
  --src . \
  --requirements requirements.yml \
  --inventory inventory.ini \
  --playbooks sthings.container.homerun2_led_catcher_pi \
  --ssh-user env://SSH_USER \
  --ssh-password env://SSH_PASSWORD \
  --env-secrets file:ansible.env \
  --parameters "ansible_become_password='{{ lookup(\"env\", \"ANSIBLE_PASSWORD\") }}' \
led_api_token='{{ lookup(\"env\", \"LED_API_TOKEN\") }}' \
led_mode=full led_redis_addr=192.168.10.179 led_consumer_group=homerun2-led-matrix \
led_profile_src=/src/profile.yaml led_redis_stream=messages,ambient led_ui_stream_presets=messages,tabletennis \
led_redis_password='{{ lookup(\"env\", \"REDIS_PASSWORD\") }}' \
led_catcher_version=v0.32.0 led_base_path=/matrix \
led_tls_hostname=matrix.sthings.lab led_tls_ip_sans=192.168.10.120 \
led_idle=clock led_idle_style=rotate led_idle_color_mode=daylight \
led_display_queue=3 led_redis_startup_timeout=0 \
run_id=$(date +%s%N)" \
  --progress plain

rm -f ansible.env
```

| Parameter | |
|---|---|
| `led_catcher_version` | the homerun2-led-catcher release to check out; `/healthz` reports it. v0.13.0 or later for the `card` kind [`profile.yaml`](./profile.yaml) uses. v0.23.0 adds `https://` URLs as images and playlists (`PUT /matrix/display/playlist`, the **Playlist** rows of the Panel control), [homerun2-led-catcher#146](https://github.com/stuttgart-things/homerun2-led-catcher/issues/146). v0.24.0 to v0.27.2 add a picture chosen by the message, overlays, and the scoreboard's colours, header and point marker (#149 to #157). v0.27.3 accepts `REDIS_STARTUP_TIMEOUT=0` ([#158](https://github.com/stuttgart-things/homerun2-led-catcher/issues/158)). v0.28.0: the scoreboard says LIVE behind a red dot instead of "BIS 11", in bigger 12x24 digits (#160). v0.29.0 adds the idle clock's faces and colour modes, v0.30.0 clock faces as playlist items ([#162](https://github.com/stuttgart-things/homerun2-led-catcher/issues/162)). v0.31.0 adds `ambient` rules: the radio programme shows only on a free panel and any notification cuts it off ([#161](https://github.com/stuttgart-things/homerun2-led-catcher/issues/161)). v0.32.0: programme also plays over a held score unchanged for 60 s (`AMBIENT_AFTER_HOLD`), which comes back afterwards -- the Pong demo held it almost always ([#166](https://github.com/stuttgart-things/homerun2-led-catcher/issues/166)) |
| `led_base_path=/matrix` | every route under `/matrix`, the key homerun2-dev's portal uses for the Pi ([why](../../clusters/homerun2-dev/README.md#the-real-devices-led-matrix-and-wled)); `/healthz` and `/health` stay at the root. Needs v0.18.0, and v0.19.0 for the portal card's fragment |
| `led_tls_hostname`, `led_tls_ip_sans` | the certificate's names; without `led_tls_hostname` no certificate and no Caddy |
| `led_idle=clock` | the clock between displays, set in the unit, so it survives restarts (`led_idle_color`: a colour name or `r,g,b`) |
| `led_idle_style=rotate`, `led_idle_color_mode=daylight` | a different face every 5 minutes (classic, big seven-segment, binary, German word clock, analog; each once a round, shuffled), in a colour that follows the time of day: blue at night, orange at sunrise, sky at noon, red at sunset. `led_idle_interval` changes the 300 s slot. The choice depends on the time alone, so the portal's `/ui/matrix` (this Pi's own UI) and the panel always agree. Needs led-catcher v0.29.0 and collection 26.1117.1539 ([homerun2-led-catcher#162](https://github.com/stuttgart-things/homerun2-led-catcher/issues/162), stuttgart-things/ansible#1458) |
| `led_display_queue=3` | up to 3 finite displays wait their turn, first in first out, instead of the newest waiting one replacing the rest: a burst (three Flux `Ready=True` flips within seconds) reaches the panel in full. A held display (the table-tennis score) is still replaced at once. Needs led-catcher v0.21.0 ([#142](https://github.com/stuttgart-things/homerun2-led-catcher/issues/142)); every drop is logged (`display dropped before reaching the panel`) and `GET /matrix/display` reports the queue |
| `led_redis_startup_timeout=0` | retry homerun2-dev's Redis without a limit instead of exiting after the default 120s. The Pi usually boots before the cluster: after the power cut on 2026-11-04 the catcher gave up, and the page showed 502 until systemd restarted it. Needs led-catcher v0.27.3 and collection 26.1104.1523 ([homerun2-led-catcher#158](https://github.com/stuttgart-things/homerun2-led-catcher/issues/158), stuttgart-things/ansible#1438) |
| `led_mode=full`, `led_redis_addr` | the panel consumes homerun2-dev's streams from `redis-stack-lb` on `192.168.10.179` (see [its README](../../clusters/homerun2-dev/README.md#the-real-devices-led-matrix-and-wled)); the web UI and `/display` stay. `standalone` drops Redis again |
| `led_consumer_group` | **not** the default `homerun2-led-catcher`: the simulator in the cluster reads with that group, and two consumers in one group each get half the messages |
| `led_profile_src` | [`profile.yaml`](./profile.yaml) in this directory, at `/src` inside the Dagger container. Installed on every run, and the catcher restarts when it changes: edit it here, not on the Pi |
| `led_redis_stream=messages,ambient` | the cluster's messages and `ambient`, the radio programme between notifications ([homerun2-radio-pitcher](../../clusters/homerun2-dev/homerun2-radio-pitcher.yaml)), which the profile's `radio` rule shows only on a free panel. **Not `tabletennis`** since 2026-11-18: the Pong demo scores 10 to 20 points a minute around the clock, so its held score kept the panel busy and every radio card was dropped (`dropped (busy)`), even with led-catcher v0.32.0's 60 s rule ([#166](https://github.com/stuttgart-things/homerun2-led-catcher/issues/166)). Switch it on for a real match, see [Table tennis](#table-tennis). A comma makes the play write `REDIS_STREAMS` (`container` collection 26.1025.1511 and later, stuttgart-things/ansible#1421) |
| `led_ui_stream_presets` | the `messages` / `tabletennis` buttons in the demo UI, for looking at one stream alone |
| `led_redis_password` | written to `/etc/default/led-catcher` beside the token |
| `led_api_token` | the bearer token for `POST /display`, written to `/etc/default/led-catcher` (`0600`) |
| `run_id` | **must change on every call**. Dagger caches the `ansible-playbook` step, and without it a second call replays the first result and never reaches the Pi |

`VAULT_TOKEN` can be left out of `ansible.env` while the certificate is valid.
The play then reports `certificate ok before this run` and changes nothing.

## Operate

```bash
curl -s https://matrix.sthings.lab/healthz

# put something on the panel (the token from /etc/default/led-catcher)
curl -s -X POST https://matrix.sthings.lab/matrix/display -H "Authorization: Bearer $LED_API_TOKEN" \
  -H 'Content-Type: application/json' -d '{"kind":"text","text":"HELLO","color":"success"}'

# the clock: switch it or its colour at runtime (not persisted; the unit's LED_IDLE wins after a restart)
curl -s -X PUT https://matrix.sthings.lab/matrix/display/idle -H "Authorization: Bearer $LED_API_TOKEN" \
  -H 'Content-Type: application/json' -d '{"mode":"clock","color":[255,140,0]}'
# one face or another colour mode for now (v0.29.0; the unit's led_idle_style wins after a restart)
curl -s -X PUT https://matrix.sthings.lab/matrix/display/idle -H "Authorization: Bearer $LED_API_TOKEN" \
  -H 'Content-Type: application/json' -d '{"mode":"clock","style":"words","colorMode":"random"}'

# a playlist of GIFs from visual_aid/ or https URLs: shuffled, 20 s each, for 10 min
# (omit total for endless; messages interrupt it, then it plays on; v0.23.0)
curl -s -X PUT https://matrix.sthings.lab/matrix/display/playlist -H "Authorization: Bearer $LED_API_TOKEN" \
  -H 'Content-Type: application/json' \
  -d '{"images":["schwarz_stimmung_froehlich.gif","grau40_stimmung_traurig.gif"],"order":"random","duration":20,"total":600}'
curl -s -X DELETE https://matrix.sthings.lab/matrix/display/playlist -H "Authorization: Bearer $LED_API_TOKEN"
```

GIFs for the panel go to `~/homerun2-led-catcher/visual_aid/` on the Pi
(`scp *.gif sthings@matrix.sthings.lab:~/homerun2-led-catcher/visual_aid/`) and are
listed in the UI at once. They are untracked in the checkout, so a run of the play
leaves them alone. Images fetched from URLs are cached in `/tmp/led-catcher-remote`.

The demo UI's **Panel control** does the same with the token typed in.

```bash
journalctl -u led-catcher -f     # on the Pi
journalctl -u caddy -f
```

## Table tennis

zaehlwerk pitches each score onto the `tabletennis` stream. The panel only
shows it while subscribed to that stream, and switching is done by hand, as on
the cluster's simulator ([why](../../clusters/homerun2-dev/README.md#tabletennis-is-a-stream-nobody-reads-and-that-is-the-decision)):
the **tabletennis** button on https://matrix.sthings.lab/matrix/ before the match, and
**reset** afterwards (back to `messages,ambient` from the unit). The panel does
not read it all the time: the Pong demo plays without a pause and would keep the
radio programme off the panel (`led_redis_stream` above). During a match the
radio only gets on in a pause of 60 s or more and the next point cuts it short
(led-catcher v0.32.0, #166). The score stays up between points
(`tabletennis-score` in [`profile.yaml`](./profile.yaml): `kind: static`,
`hold: true`). A restart falls back to `messages`, because the switch is not
persisted.

From a terminal:

```bash
# a match: score, cluster messages and the radio
curl -s -X POST https://matrix.sthings.lab/matrix/streams -H 'content-type: application/json' -d '{"streams": ["messages", "tabletennis", "ambient"]}'
# afterwards
curl -s -X POST https://matrix.sthings.lab/matrix/streams -H 'content-type: application/json' -d '{"streams": ["messages", "ambient"]}'
```

`/streams` is unauthenticated, like on the cluster. Anyone on the lab network
can switch the panel.

## Known state

- **Under-voltage.** `vcgencmd get_throttled` reported `0x50005` (2026-09-21):
  under-voltage now, throttled now, both have happened before. Still there on
  2026-09-28: `0xd0005`, which adds a soft temperature limit having been hit. The ARM clock
  stays at 600 MHz. Needs a 5.1 V/2.5 A supply with a short, thick cable, and
  the panel powered through the HAT rather than from the Pi.
- **Load.** The matrix library's refresh thread keeps core 3 (reserved with
  `isolcpus=3`) at ~75–80 %, lit or dark: that is by design. The catcher itself
  uses 2–10 %, 72 MB RSS.
- **After a crash** `Restart=always` brings the service back in ~15 s: 5 s
  `RestartSec` plus ~6 s of Python start-up on this board.
- Hardware test results: homerun2-led-catcher
  [#96](https://github.com/stuttgart-things/homerun2-led-catcher/issues/96),
  [#76](https://github.com/stuttgart-things/homerun2-led-catcher/issues/76),
  [#77](https://github.com/stuttgart-things/homerun2-led-catcher/issues/77),
  [#78](https://github.com/stuttgart-things/homerun2-led-catcher/issues/78).
