# Versions installed by this release of TAK Easy Server.
# Change these only together with a full install test.
@{
    OpenTAKServer   = '1.8.4'
    WebUI           = 'v1.8.2'
    MediaMTX        = '1.13.0'
    # SHA-256 of the downloads above; provision.sh refuses anything else (security review F8).
    WebUISha256     = '1978133347ff92a7ef3c4ad8fba62683417729e50a8a75f7136d636a0656322c'
    MediaMTXSha256  = 'a5d54f97265f2caf5822877b31f5ea86afedf17f489566dab5a8dd6c43f5acda'
    UbuntuRootfsUrl = 'https://cloud-images.ubuntu.com/wsl/releases/24.04/current/ubuntu-noble-wsl-amd64-wsl.rootfs.tar.gz'
    # Pinned: the "current" image is replaced in place when Ubuntu publishes a new one.
    UbuntuRootfsSha256 = '8251e27ffff381a4af5f41dcb94d867de3e0d9774a9241908ab34555d99315ea'
}
