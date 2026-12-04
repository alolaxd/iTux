<p align="center"><img src=".github/logo.png" width="160" alt="iTux logo"></p>

<h1 align="center">iTux</h1>

<p align="center">Real Linux on your iPhone and iPad, no jailbreak</p>

iTux runs a full fedora linux vm right on your device with qemu and jit from stikdebug, the end goal is a proper gaming setup with steam and real games running on it

it's still early so here's where it actually is right now

- fedora 45 boots in the app with internet and sudo
- the x86 engine (fex, wine and dxmt) passes all its tests on ipad
- on the first start fedora sets up a full desktop (labwc) with gpu acceleration through virgl, everything comes straight from fedora
- the desktop runs at 60 fps on an ipad 10th gen
- there's a top bar with apps, steam, files and a terminal, right click the desktop for every app
- fex is installed so x86 stuff can run, mangohud and gamemode are there for games
- you can pick how much ram, how many cpu cores, how big the disk is and the resolution, plus extra qemu arguments in expert mode
- steam is set up but hasn't been tested yet, that's next
- updates to the desktop install themselves on the next boot and keep your files

## What you need

- ipad (10th generation) or newer (all M-series ipad airs and pros are supported), or iphone 13 or newer
- a way to sideload, sidestore or altstore or sideloadly all work
- stikdebug to turn on jit
- a few gb free to start, the disk only takes up space as fedora fills it

## installing

1) grab the ipa from [releases](https://github.com/alolaxd/iTux/releases) and sideload it
2) open itux and turn on jit with stikdebug
3) tap download, fedora downloads inside the app itself straight from fedora's servers, it checks and unpacks it for you so there's nothing else to grab
4) hit start, the first start sets up the desktop and takes 5 to 20 minutes, after that it's about a minute

the login is `gamer` with the password `gamer`, change it with `passwd` once you're in

if you already have the fedora minimal raw xz image you can drop it into the itux folder in the files app and it'll use that instead of downloading

## Building it yourself

you need a mac with xcode and docker desktop if you want to build the guest image too

```sh
git clone --recursive https://github.com/alolaxd/iTux
cd iTux
Scripts/build-vm.sh ios                  # qemu for ios
Scripts/build-angle.sh --platform=device # angle for the gpu side
Scripts/build-guest.sh                   # the fedora desktop image
Scripts/build-ipa.sh                     # the app itself
```

## credits

thank you to these people for making iTux possible

- [qemu](https://www.qemu.org)
- [utm](https://github.com/utmapp/UTM), the virglrenderer and libepoxy forks come from there
- [fex-emu](https://github.com/FEX-Emu/FEX)
- [wine](https://www.winehq.org)
- [dxmt](https://github.com/3Shain/dxmt)
- [fedora](https://fedoraproject.org)
- the arm64 steam launcher is based on the one from [rocknix](https://github.com/ROCKNIX/distribution)

iTux isn't affiliated with apple, valve or fedora

## license

[gpl v2 or later](LICENSE)
