# Packages with no config of their own; the configured ones live in home/programs.
{ pkgs, pkgsUnstable, ... }:
with pkgs;
let

  cli = [
    bottom # btm
    fd
    ffmpeg
    file
    p7zip
    ripgrep # rg
    rsync
    unzip
    wget
    yt-dlp
    wl-clipboard
  ];

  dev = [
    # Also wrapped inside nvim; on PATH so VS Code's Nix IDE finds it.
    nixd
    nixfmt
    gnumake
    gcc
    nodejs
    python3
  ];

  devops = [
    # Secrets are edited from any machine; only decryption keys are per-machine.
    age
    openbao
    sops
    gopass
    pkgsUnstable.yopass
    cmctl
    (callPackage ./cue.nix { })
    fluxcd
    (callPackage ./flate.nix { })
    go-task # task
    helmfile
    pkgsUnstable.krr
    kubeconform
    kubectl
    kubernetes-helm
    kustomize
    makejinja
    talhelper
    yq-go
  ];

in
{
  home = {
    packages = cli ++ dev ++ devops;
  };
}
