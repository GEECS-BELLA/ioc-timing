# Generic IOC ioc-timing

Timing and delay generators on plain EPICS records, for GEECS (geecs-epics
decision 14: setpoint devices are plain records; decision 11: one image per
family). Built on epics-containers' `epics-base` developer image with the
template's iocStats, pvlogging and autosave, plus:

| Module | Version | Source | Reuse (decision 10) |
|---|---|---|---|
| asyn | R4-46 | upstream ibek-support recipe | tier 1, dependency |
| linux-gpib (user library `libgpib`), only with `--build-arg WITH_GPIB=yes` (host builds; never in a published image) | 4.3.7, release tarball pinned by SHA-256 | [linux-gpib](https://sourceforge.net/projects/linux-gpib/) (GPL-2.0-or-later) | a **system component**, like the kernel or Aravis: outside decision 10's EPICS-code tiers, installed at a pinned version, never copied into a repo (the maintainer, 2026-12-11) |
| delaygen | a2e58d7 (master, 2026-08; R1-2-4 + the IOC moved out + `%.11e` write formats) | [epics-modules/delaygen](https://github.com/epics-modules/delaygen) (APS BCDA; synApps licence) | tier 1, dependency, with one build-time patch (below) |

`delaygen` also carries the Colby PDL100A and Coherent SDG support; the
DG645 driver (`drvAsynDG645.dbd`) and the DG535's devGpib support
(`devDG535.dbd`, below) are registered. The others join
`delaygen.install.yml`'s `dbds` when a device needs them. The
pin is a commit, not the R1-2-4 tag, because the tag's `src/Makefile` also
builds the module's example IOC, whose dbd needs calc's `sseq` record and
StreamDevice; upstream moved that IOC out afterwards (`delaygen.install.yml`).

## Build

No vendor code is inside, so the image is published: CI builds on every push
and, on a git tag (CalVer `YYYY.M.N`, never re-pushed), pushes
`ghcr.io/geecs-bella/ioc-timing-runtime:<tag>` and
`ghcr.io/geecs-bella/ioc-timing-developer:<tag>`, and the release job attaches the
ioc schema and `versions.json` to the GitHub release. Both packages are made
public once, by hand, after the first tag creates them (ghcr creates them
private); from then hosts pull with no credentials. Hosts never build, with
one exception: the DG535's GPIB build (`WITH_GPIB=yes`, "DG535" below), built on its host as `ioc-timing:local`, never published, until a second DG535 exists (the maintainer, 2026-12-11). A
pre-release tag (`2026.10.2b1`) publishes a branch for bench work.

A local build, for development (and, with the switch, the DG535's host build):

```
DOCKER_DEFAULT_PLATFORM=linux/amd64 TARGET=runtime TAG=ioc-timing:local ./build  # amd64, emulated on Apple silicon
TARGET=runtime TAG=ioc-timing:local ./build --build-arg WITH_GPIB=yes      # the DG535's, on its host (amd64)
```

`./build` with no `TARGET` and `TAG` builds the developer target as
`ec_test`; the instance needs the runtime target as `ioc-timing:local`.

The compose files in geecs-epics pin `ghcr.io/geecs-bella/ioc-timing-runtime:<tag>`;
a bump is a new tag here and one line there. The exception is the DG535's
(`u-1hzshiftedbox`): `ioc-timing:local` with `x-host-build`, its compose
file naming the commit of this repo it is built from.

## DG645

`drvAsynDG645` is an asyn port driver over an asyn octet port (the DG645's
raw-socket interface, TCP 5025, or its RS-232 port behind a terminal server),
with `drvDG645.db` on top: per delay channel A to H the reference channel
and the delay (`DLAY?c`, read as the pair `d,t`), per output T0, AB, CD, EF,
GH the amplitude, offset and polarity (`LAMP?b`, `LOFF?b`, `LPOL?b`), the
trigger source, level, rate, inhibit, holdoff and prescalers, burst mode,
the interface configuration, and the status word the driver keeps from
`LERR?`. The ibek entity, in
`ibek-support-geecs/delaygen/delaygen.ibek.support.yaml`:

- `delaygen.DG645` — the IP port (`<name>_IP`, CR LF in, LF out), the
  driver and the database under `P` + `R`; `clear_status_at_init` (below)
  and `trace` (every byte on the console from before the first query).

### What the stock driver sends at start, and the patch

Read in the sources before anything ran (`drvAsynDG645.cpp`,
`drvDG645.db`, asyn's `devAsynFloat64.c` / `devAsynInt32.c`):

1. `drvAsynDG645()` (iocsh, before iocInit) sends `*IDN?`, `LERR?` and
   then **`*CLS`**. `*CLS` is a write: it clears the instrument's standard
   event status register, its instrument status register and its error
   queue, which are shared by every interface of the instrument, so a
   LabVIEW device or an operator reading them loses what was there.
2. At iocInit every readback record has `PINI YES` and sends its query; the
   output records read the device at init too (asyn's `initAo`,
   `initBo`/`initMbbo`/`initLo` "Read the current value from the device"),
   again queries. The delay setpoints are synchronised from the readbacks
   through a `seq` that disables the writer record first
   (`$(P)$(R)<c>DelaySeq`), so no delay is written back at boot.
3. After iocInit nothing is sent until a record processes: every readback
   is `SCAN Passive` and the driver has no poller, so a setting changed from
   the front panel or another interface is not seen until a record is
   processed (`caput <pv>.PROC 1`, or a `SCAN` set after boot).

`LERR?` is a query by form but pops one entry from the instrument's single
error queue; `*ESR?` and `INSR?` (the `EventStatusLI` record, not read at
boot) clear on read. They are left as upstream has them.

`dg645-init-clear-status.patch` (applied by `delaygen.install.yml` on
upstream a2e58d7; it also applies to the R1-2-4 tag) adds one
iocsh variable, defaulting to upstream's behaviour, declared in
`drvAsynDG645.dbd` so that iocsh's `var` can set it (without the
`variable()` line `var` prints "No known var" and the stock behaviour runs):

| Variable | 1 (upstream) | 0 |
|---|---|---|
| `DG645InitClearStatus` | `*CLS` after `*IDN?` and `LERR?` at driver init | no `*CLS`: initialisation is `*IDN?` and `LERR?` only |

The `DG645.clear_status_at_init` parameter renders it and **defaults to
false**: in GEECS the first DG645s are ported read-only while their LabVIEW
devices stay the production path, and an IOC start must leave the
instrument's status alone. With it false, a boot sends the instrument
nothing but queries, checked against the protocol fake in geecs-epics
(`sim/dg645_sim.py`, which logs any non-query as `WRITE`). Two other `*CLS`
paths exist and are not reached in a read-only instance: the
`StatusCheckingBO` record sends one when a client re-enables status
checking (the access file refuses every put), and `StatusClearBO` is a
client's explicit request. The change is worth proposing upstream (an
optional `*CLS`); until then it lives here.

### Known gaps in the upstream driver (a2e58d7)

- **No poll.** See item 3 above: readbacks are the boot reading until a
  record is processed.
- **Status PV semantics.** `StatusLI` is the last `LERR?` the driver read,
  updated only after the driver's own writes (status checking "at the
  driver level"), not a poll of the instrument's error queue.

### Testing without hardware

geecs-epics `hosts/sim/compose.yaml` (profile `timing`) runs this image
against the DG645 fake on the real `dgtest1` config, with the fake's log as
the transcript of what the IOC sent.

## Licence

GEECS's own work here (the Dockerfile changes, the ibek support files and
patches under `ibek-support-geecs/`, the docs) is under `LICENSE`, the GEECS
licence: BSD-style, Copyright The Regents of the University of California,
through Lawrence Berkeley National Laboratory, as in GEECS-Plugins. The files
generated from epics-containers' ioc-template keep its Apache-2.0 licence,
`LICENSE-ioc-template`. The EPICS modules the image builds (fetched at build
time, not vendored) carry their own licences, listed in the table above.

## Template Info
This repository was generated by
[ioc-template](https://github.com/epics-containers/ioc-template) 4.8.0
(`copier update -a --trust .` to update). The devcontainer and `./build`
work as in every epics-containers generic IOC; the IOC binary links
`$(SUPPORT)/delaygen` through `ibek`.

## DG535

The SRS DG535 is GPIB only. Here it is delaygen's devGpib support (DTYP
`dg535`, `devDG535.db`, unpatched) on asyn's `drvLinuxGpib`, for an NI
GPIB-USB-HS on a Linux host (geecs-epics `docs/devices/srs-dg535.md`):

- **A host build only.** The GPIB layer is behind a build switch,
  `WITH_GPIB` (default `no`): `TARGET=runtime TAG=ioc-timing:local ./build
  --build-arg WITH_GPIB=yes` on the host builds it. CI never sets it, so no tag of this
  repo publishes libgpib or drvLinuxGpib, and the CI step "No libgpib in a
  published image" fails a build that carries it. The maintainer's ruling
  (2026-12-11): the DG535 image stays host-built until a second DG535
  exists, and is not published while libgpib's licence question stands.
- **libgpib** (linux-gpib-user 4.3.7, with the switch) is built in the
  developer stage from the release tarball, its SHA-256 checked, with no
  language bindings and no documentation; the runtime stage copies
  `libgpib.so.0*` only (from `/opt/gpib-runtime`, empty without the switch). `gpib_config`,
  the kernel modules and the udev rules belong to the host (geecs-epics'
  Ansible, `docs/runbooks/ioc-host.md`, "The DG535 over GPIB"). At run time
  the library reads the board's name from the file `IB_CONFIG` names (the
  instance's `gpib.conf`) and opens `/dev/gpib<minor>`, which the container
  is given. The image has no `/etc/gpib.conf`: an instance must set
  `IB_CONFIG`, or `ibfind` fails (ECNF) and the port never connects.
- **asyn with `LINUX_GPIB=YES`** (with the switch): asyn's `configure/CONFIG_SITE` includes
  `$(TOP)/../CONFIG_SITE.local` after its own `LINUX_GPIB=NO`, so the
  Dockerfile writes `/epics/support/CONFIG_SITE.local` before asyn's build
  (the upstream recipe stays the only copy: ansible's find step allows one
  per module) and appends `drvLinuxGpib.dbd` to the IOC's dbd list.
  `GpibBoardDriverConfig(port, autoConnect, boardIndex, timeout, priority)`
  then configures a board; devGpib names the port `L<link>`.
- **What reaches the instrument**: a boot sends queries only (no output
  record processes at init; `readParamsFO` polls every setting every 5 s);
  the board's connect is `ibfind` and the device's `ibdev`, neither of which
  sends a bus command. Proven on geecs-epics' DG535 fake through an asyn IP
  port in place of the board (`services/undulator/timing/u-1hzshiftedbox/
  records/2026-12-11-fake-boot.md`); the GPIB half is the bench's.
- **A trap in the image, worked around in the instance**: devGpib's `mbbi`/`mbbo` init
  (`devCommonGpib.c`) fills empty state strings by walking a pointer from
  `ZRST` across the record and `strncpy`-ing each; this image's compiler
  fortifies `strncpy`, and the IOC aborts at iocInit ("buffer overflow
  detected"). geecs-epics' `families/timing/dg535_states.db` names every
  state first, so the C copies nothing. The defect is the image's (asyn's
  devGpib under this compiler): any devGpib database that leaves named
  mbbi/mbbo states empty aborts the same way. Building asyn without fortify
  (`USR_CFLAGS += -U_FORTIFY_SOURCE`) or a declared patch would remove it
  at the source; not done here (unproven: a rebuild and a fake run), and an
  upstream report to asyn is owed.
- **Licence**: libgpib is GPL-2.0-or-later and the IOC links it
  dynamically, so an image built with the switch carries GPL object code
  beside this repo's LBNL BSD licence. It is therefore never published
  (above): the host builds it from the pinned public source. Whether a
  published GPIB image is acceptable stays the maintainer's open question.
