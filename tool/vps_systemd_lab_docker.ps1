# H1.2 VPS lab: disposable Ubuntu container with systemd as PID 1.
# Validates the Companion/Push Relay units, provisioning, Caddy TLS, health checks
# and rollback (tool/vps_lab/lab_inside.sh). Everything is removed at the end.
# Needs Docker with privileged containers (systemd + unit sandboxing). No ports are
# published; no host directory is mounted.
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$id = [guid]::NewGuid().ToString('N').Substring(0, 10)
$name = "agentdeck-h12-$id"
$image = "$name-image"
$ctx = Join-Path $env:TEMP $name
$exitCode = 1

$dockerfile = @'
FROM ubuntu:24.04
ENV DEBIAN_FRONTEND=noninteractive container=docker
RUN apt-get update -q \
 && apt-get install -y -q --no-install-recommends systemd systemd-sysv dbus python3 tmux git caddy curl ca-certificates iproute2 procps util-linux shellcheck \
 && rm -rf /var/lib/apt/lists/* \
 && systemctl mask systemd-udevd.service systemd-udevd-kernel.socket systemd-udevd-control.socket getty.target console-getty.service systemd-networkd-wait-online.service \
 && systemctl disable caddy.service
STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]
'@ -replace "`r`n", "`n"

try {
  New-Item -ItemType Directory -Path $ctx -Force | Out-Null
  [System.IO.File]::WriteAllText((Join-Path $ctx 'Dockerfile'), $dockerfile, [System.Text.UTF8Encoding]::new($false))
  docker build -q -t $image $ctx | Out-Null
  if ($LASTEXITCODE -ne 0) { throw 'docker build failed' }

  docker run -d --name $name --hostname vpslab --privileged --cgroupns=private `
    --tmpfs /run --tmpfs /run/lock $image | Out-Null
  if ($LASTEXITCODE -ne 0) { throw 'docker run failed' }

  docker exec $name mkdir -p /src/tool | Out-Null
  docker cp (Join-Path $repo 'server') "${name}:/src/server" | Out-Null
  docker cp (Join-Path $repo 'deploy') "${name}:/src/deploy" | Out-Null
  docker cp (Join-Path $repo 'tool\vps_lab') "${name}:/src/tool/vps_lab" | Out-Null
  # Windows checkouts may contain CRLF; Linux needs LF (as git would produce there).
  docker exec $name bash -c "find /src -type f ! -name '*.png' -exec grep -Il . {} + | xargs sed -i 's/\r$//'; rm -rf /src/server/tests; find /src -name __pycache__ -prune -exec rm -rf {} +; chmod +x /src/deploy/vps/*.sh /src/tool/vps_lab/*.sh"

  docker exec $name bash /src/tool/vps_lab/lab_inside.sh
  $exitCode = $LASTEXITCODE
}
finally {
  docker rm -f $name 2>$null | Out-Null
  docker rmi -f $image 2>$null | Out-Null
  Remove-Item -Recurse -Force $ctx -ErrorAction SilentlyContinue
}
exit $exitCode
