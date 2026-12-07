# Upstream files

The files in this folder are copied unchanged from
[brian7704/OpenTAKServer-Installer](https://github.com/brian7704/OpenTAKServer-Installer)
at commit `0381aac9f9b62fe536a110b39746191163501a63`, licensed GPL-3.0.

They are copied rather than downloaded at install time so that each release of
TAK Easy Server installs a known, tested set of files.

| File | Upstream path |
| --- | --- |
| `nginx/ots_http` | `nginx_configs/ots_http` |
| `nginx/ots_https` | `nginx_configs/ots_https` |
| `nginx/ots_certificate_enrollment` | `nginx_configs/ots_certificate_enrollment` |
| `nginx/rabbitmq` | `nginx_configs/rabbitmq` |
| `nginx/mediamtx` | `nginx_configs/mediamtx` |
| `mediamtx.yml` | `mediamtx.yml` |
| `rabbitmq.conf` | `rabbitmq.conf` |

To update them, copy the new versions from upstream, update the commit above,
and run the full install test before release.
