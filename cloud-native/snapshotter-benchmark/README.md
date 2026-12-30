# For large AI images, is there a better option than overlayfs in containerd?

[한국어](README_ko.md)

This measurement started from a question: "For images like AI images, which are much
larger than typical images and are used somewhat differently, might there be a better
option than overlayfs, which containerd uses by default?" A single layer of an AI image
reaches several GB (one vLLM layer is 5.97GB compressed), and when a container starts it
reads large files such as the CUDA libraries and many small files such as the torch
package. Large model weights are usually
kept out of the image and fetched from object storage at run time
([EKS best practices](https://docs.aws.amazon.com/eks/latest/best-practices/aiml-performance.html)), so what a node pulls is a
runtime image with CUDA, PyTorch, and an inference engine but no weights, and that is what
this study measured. Every new node has to pull that image from scratch when a cluster
scales out, which is why GKE, AKS, and EKS each offer a separate feature to pull images
faster ([GKE Image streaming](https://docs.cloud.google.com/kubernetes-engine/docs/how-to/image-streaming),
[AKS Artifact Streaming](https://github.com/Azure/AKS/releases/tag/2026-07-17),
[SOCI parallel pull on EKS](https://docs.aws.amazon.com/eks/latest/best-practices/aiml-performance.html)). The
scope covers environments that use containerd directly and Docker Engine 29 or
later with the containerd image store. From 29 on, a fresh Docker Engine install
uses the containerd image store by default. CRI-O and Podman are not in scope,
because they use a separate storage layer called containers/storage instead of
containerd.

A snapshotter here is the containerd component that unpacks the image layers
containerd has pulled, stores them on the node disk, and mounts them as the root
filesystem a container uses. The default, overlayfs, unpacks each layer into a
directory and presents the layers stacked on top of each other. The other
candidates store layers as filesystem images (erofs), filesystem snapshots (zfs,
btrfs), or block devices (devmapper, blockfile). The form each candidate leaves
layers in is listed in the [Snapshotters and
settings](#snapshotters-and-settings) section.

I measured the 7 snapshotters included in the official containerd 2.4.1 binary,
using CUDA, vLLM, and NeMo images (4.9~20.0GB compressed). The measured stages
are unpack, where the node unpacks and stores the layers after the image is
downloaded, and the stage after that, where a container reads files in the
image. I did not measure methods that shorten the stage of fetching images from
the registry (lazy loading, P2P distribution, baking images into the node image). Which snapshotter
suits which node is covered in the [blog post](https://kuberneteslab.dev/en/blog/snapshotter-benchmark/).

The measurement node is 1 VirtualBox VM (arm64, 8 vCPU, 16GB) running on a
MacBook Pro M4 Pro 48GB. Unless noted otherwise, table values are medians from
the 2026-10-26~27 measurement (10 conditions x 5 rounds).

## Summary by candidate

To give the conclusion first, no snapshotter was better than overlayfs on every
metric. So for each candidate, the table below separates what it does better
than overlayfs from what it costs in exchange (containerd 2.4.1; images in the
order CUDA, vLLM, NeMo). On containerd main before the 2.5 release, the erofs
unpack results changed; the "Preliminary measurement of the next version"
section covers this separately. With the default configuration, switching
only the snapshotter away from overlayfs shortened unpack by 10\~12% at most
(erofs on NeMo), and by 10\~13% when both sides had parallel unpack (4) enabled.
By contrast, on the same snapshotter, zstd layers shortened unpack by 29\~55% and
parallel unpack by 10\~59%; see "zstd layers and parallel unpack".

| Candidate | Better than overlayfs | Cost |
|---|---|---|
| erofs | Image deletion 0.17s (overlayfs 10.6s), small-file reads 75\~76% shorter, unpack -4%, -12% (CUDA, NeMo). With the pre-converted cache, pull takes 0.1\~0.44s | vLLM unpack +35%, memory during unpack 0.28~0.54GiB, 2.16GB less kubelet available memory (availableBytes) with 8 pods, no page cache sharing between containers. import torch is +1%, -6%, so the small-file read difference does not show up there |
| zfs | Disk 34~46% smaller (lz4 compression), image deletion 3.4s, page cache shared between containers | Unpack +2\~11%, ARC (Adaptive Replacement Cache, the zfs memory cache) 6.0\~12.9GiB during unpack (4.3\~4.5GiB with a 4GiB ARC cap), small-file reads 32\~46% longer, import torch +22\~25% |
| devmapper | Image deletion 0.81s. With a thin-pool (pool below) using 512KiB data blocks, large-file reads 30% shorter (but with 8 pods, 1.87GB less available memory than the 64KiB pool) | Unpack +19\~42%, disk 6\~19% larger, large-file reads 2.6\~2.7x with a 64KiB data block pool (the development example value in the containerd docs), small-file reads 53\~57% longer, import torch +34% |
| blockfile | Image deletion 0.13s | Unpack +8~18%, 4.31GB less kubelet available memory with 8 pods, uses 2x the page cache, kubelet image disk accounting at 2.7x the device capacity |
| btrfs, native | None | Cannot pull an image with 100 layers (NeMo) |

![Each candidate compared with overlayfs](figures/tradeoff-en.svg)

![Available memory after creating 8 identical vLLM pods: kubelet view and kernel view](figures/kubelet-en.svg)

## Summary by metric

In the table below, values in % are differences relative to overlayfs, and
images are in the order CUDA, vLLM, NeMo.

| Metric | Result |
|---|---|
| Unpack | erofs is -4%, +35%, -12%; devmapper +23%, +19%, +42%; blockfile +18%, +8%, +18%; zfs +2%, +6%, +11%. erofs is slow on vLLM in containerd 2.4.1 because mkfs.erofs 1.9.4 takes a long time to process 70,651 entries packed into a single directory. With the default on main before the 2.5 release (the built-in Go converter), this delay was gone, but vLLM unpack was still 16% longer than overlayfs on 2.4.1 ("Preliminary measurement of the next version" and "zstd layers and parallel unpack" sections) |
| Shortening unpack | The percentages in this row are against the gzip default without parallel unpack, not against overlayfs, and were measured on a laptop VM with containerd's built-in gzip decompression. Recompressing layers with zstd shortened unpack by 29\~55% on all 5 snapshotters, and parallel unpack (4) shortened it by 10\~59% on overlayfs and erofs. Together they made overlayfs 67\~74% shorter ("zstd layers and parallel unpack") |
| Memory consumption during unpack | overlayfs, devmapper, and blockfile use 0.04\~0.20GiB, and erofs 0.28\~0.54GiB. zfs grew to 6.0\~12.9GiB as the ARC grew, and was 4.3\~4.5GiB with the ARC capped at 4GiB |
| Disk | zfs (lz4 compression) is 34\~46% smaller and devmapper 6\~19% larger. erofs and blockfile are the same within 2% |
| Container start | All are similar at 1.18~1.30s; only blockfile on NeMo is 1.58s (+22%) |
| Large-file reads (CUDA libraries) | Only devmapper is longer, at 2.6\~2.7x. In the 64KiB data block pool (the development example value in the containerd docs), reads are split into block-sized requests, giving about 70,500 requests for the 4.56GB of CUDA. The 512KiB data block pool issues about 9,540, and its reads are 30% shorter than overlayfs. In exchange, with 8 Kubernetes pods, kubelet available memory is 1.87GB lower than with the 64KiB pool. This condition also changes the read_ahead of the dm (device-mapper) device (how much the kernel reads ahead) from 128KiB to 1,024KiB. On the same 512KiB pool with only read_ahead fixed at 128KiB, reads were not distinct from the 64KiB pool (3.58s vs 3.86s), and available memory was also the same as the 64KiB pool (2026-10-28\~29). Conversely, raising only read_ahead on the 64KiB pool to 1,024KiB and 8,192KiB cut reads from 3.80s to 2.09s and 2.31s, but they were still longer than overlayfs on the same night (1.49s). Available memory with 8 pods was 1.80GB and 4.90GB lower than the 64KiB pool, within 0.06GB of the 512KiB pool with the same read_ahead (1.81GB, 4.95GB). At read_ahead 128KiB, reads on the 5 pools from 64KiB\~1,024KiB (64, 128, 256KiB on 2026-10-30; 512, 1,024KiB on 10-29) are within 10% of that night's 64KiB pool. At read_ahead 1,024KiB, the 128KiB pool took 1.44s, the 256KiB pool 1.16s, the 512KiB pool 1.06s, and the 1,024KiB pool 1.14s; raising it to 8,192KiB shortened only the 1,024KiB pool, to 0.82s (2026-10-30). Regardless of block size, available memory with 8 pods was lower than the 64KiB pool by 1.84\~1.92GB at read_ahead 1,024KiB and by 4.93\~4.94GB at 8,192KiB (2026-10-31). Values for the 5 block sizes and the 13 fixed read_ahead conditions are in the "Configuration variants" section, and memory with 8 pods is in the "Failures and measured risks" section |
| Small-file reads (the whole torch package) | erofs is 75\~76% shorter. blockfile split into 2 values depending on the round, and zfs is 32\~46% and devmapper 53\~57% longer |
| import torch | erofs is +1%, -6%, so the torch read difference did not carry over to import time. devmapper is +34%, zfs +22\~25%, blockfile +5\~6% |
| Image deletion (NeMo) | overlayfs takes 10.6s, zfs 3.4s, devmapper 0.81s, erofs 0.17s, blockfile 0.13s |
| containerd CPU (unpack) | Only erofs on vLLM is +44%; the rest are within ±6% |
| Page cache sharing | When 2 containers from the same image read the same file, on overlayfs and zfs the second container shares the cache. erofs and devmapper instead use additional cache equal to the amount read for each container, and blockfile uses 2x that amount. The classification was the same on arm64 (M4) and amd64 (GCP) |
| 8 Kubernetes pods | After 8 identical vLLM pods finish import torch, kubelet available memory is overlayfs 12.53GB, zfs 12.17GB, devmapper 11.02GB, erofs 10.37GB, blockfile 8.22GB. Kernel MemAvailable was the same except for the zfs family (12.99\~13.03GB), and import takes 1.8\~1.9x as long on devmapper and blockfile |

## Failures and measured risks

This lists only what I confirmed directly in measurement.

| Risk | Condition | Measurement |
|---|---|---|
| Cannot pull an image with 100 layers | btrfs, native | btrfs could not pull NeMo (100 layers) within the cell limit (90 minutes). A cell is the unit of measuring 1 condition with 1 image for 1 round. native filled the disk on ext4 and did not finish within the cell limit (5,400 seconds) on xfs. The cause is in the next row |
| CRI cancels the pull | btrfs, native | When CRI still counted requests as in progress after the download finished (a request count leak, containerd #13909) and unpack went past 5 minutes, `image_pull_progress_timeout` (default 5 minutes) cancelled the pull (NeMo in the 2026-10-20 1st-pass screening). On btrfs the pull was cancelled in 1 of 2 attempts, and the diagnostic run, which had no leak, was in a condition where it would not have been cancelled. On every layer commit, the btrfs usage calculation (`fs.DiffUsage`) compares the layers stacked so far down to file contents, so after 102.5 minutes it had reached only 98 of the 100 layers. native on xfs reached 59 layers by the cell limit (5,400 seconds). This leak occurs in the default setup (pulling through the transfer service) and was fixed in containerd 2.4.3 (2026-12-03), released after the measurement (#14618; #14619 in 2.3.8 on the 2.3 line). I did not measure again on 2.4.3, and btrfs and native were excluded for their unpack time, not for the cancellation |
| Lower kubelet available memory | erofs, devmapper, blockfile | After creating 8 pods, kubelet availableBytes was lower than overlayfs by 2.16GB on erofs, 1.51GB on devmapper, and 4.31GB on blockfile. Kernel MemAvailable showed no difference. The kubelet availableBytes difference is the same size as the difference in the sum of pod working sets (erofs +2.27GB, devmapper +1.59GB, blockfile +4.55GB) and matches the order of node Cached. In demonstrations with the eviction threshold set between the kubelet available memory of overlayfs and erofs (1 run on 2026-10-15 at 10,954Mi, 5 runs on 12-05 at 10,901Mi), only 2 pods on the erofs side were evicted every time. Pods with memory limits (768Mi~1536Mi), however, had no OOM on either overlayfs or erofs, and container memory.peak was higher on erofs (1.46GB vs 0.63GB at 1536Mi) |
| Memory on pools with a larger dm device read_ahead (it grows along with the data block) | devmapper-bs256, bs512, bs1024, bs64-ra1024, bs64-ra8192, bs512-ra8192, bs128-ra1024, bs1024-ra1024, bs256-ra8192, bs1024-ra8192 | With 8 pods, kubelet available memory was 1.87GB lower on the 512KiB pool than on the 64KiB pool (9.17GB vs 11.04GB, 2026-10-27), and node Cached was 1.84GB higher. Device reads during the pod stage rose from 2.92GB to 4.74GB. In the 2026-10-29 measurement (3 runs), it was lower by 1.11GB at 256KiB, 1.85GB at 512KiB, and 2.69GB at 1,024KiB, and node Cached and the sum of pod working sets rose by the same amount. On the same 512KiB pool with only the dm device read_ahead fixed at 128KiB, kubelet available memory, Cached, and the working set sum were within 0.01GB of the 64KiB pool, and device reads during the pod stage were 3.20GB. Pod import did not get shorter in this condition either (5.26s vs 4.66s, ranges overlap). In the 2026-10-30 measurement (3 runs), raising only the read_ahead of the 64KiB pool to 1,024KiB and 8,192KiB lowered kubelet available memory by 1.80GB and 4.90GB compared with the 64KiB pool. On the same night, the 512KiB pool was lower by 1.81GB (read_ahead 1,024KiB) and 4.95GB (8,192KiB), and the 1,024KiB pool with 128KiB by 0.03GB. Pairs with the same read_ahead are within 0.06GB regardless of block size. On this night too, node Cached and the pod working set sum rose by the same amount, and device reads during the pod stage were 2.94\~3.30GB at read_ahead 128KiB, 4.78\~4.89GB at 1,024KiB, and 7.88\~8.04GB at 8,192KiB. In the 2026-10-31 measurement (3 runs), compared with the 64KiB pool, the 128KiB pool with read_ahead 1,024KiB was lower by 1.84GB, the 1,024KiB pool with 1,024KiB by 1.92GB, and the 256KiB and 1,024KiB pools with 8,192KiB by 4.93GB and 4.94GB; the 512KiB pool (1,024KiB) on the same night was lower by 1.87GB. The 256KiB pool with 128KiB was lower by 0.07GB. Pairs with the same read_ahead are within 0.08GB regardless of block size. On this night too, node Cached and the pod working set sum rose by the same amount, and kernel MemAvailable was 13.21\~13.30GB across the 8 conditions. Device reads during the pod stage were 2.96\~3.02GB at read_ahead 128KiB, 4.78\~5.13GB at 1,024KiB, and 7.97\~8.10GB at 8,192KiB |
| Large MemAvailable drop during unpack | zfs | During unpack, MemAvailable dropped by the size of the ARC (NeMo 12.9GiB, on a 16GB node). With the ARC capped at 4GiB it is 4.3~4.5GiB. I did not measure whether the ARC is reclaimed under memory pressure |
| kubelet image disk accounting larger than the device | blockfile | kubelet imageFs usedBytes was 320GiB, 2.7x the device capacity (128.8GB). It was 256GiB before pulling vLLM and did not change before or after the 8 pods. All of these values are integer multiples of the scratch file size (64GiB). In the kubelet 1.37 source, image GC (Garbage Collection) and the eviction signal `imagefs.available` use only capacityBytes and availableBytes and do not read usedBytes. I did not confirm that GC and eviction in fact do not run. Monitoring that reads usedBytes, however, shows this value as is |
| kubelet image disk capacity is not the snapshotter disk | devmapper | imageFs capacityBytes matched the capacity of the working disk holding the containerd root (157.4GB), not the snapshotter disk |
| Space reclaimed late after deletion | blockfile | Right after the delete API returned, space was still in use in 14 of 15 cells (for NeMo, 47.3GB, almost the same as after unpack). After 30 seconds, all 15 cells were at 0.0003GB or less |
| Unreclaimable slab growth | overlayfs-xfs, devmapper-xfs | Memory consumption during NeMo unpack was 0.56GiB and 0.43GiB higher than the ext4 counterparts. At that point, unreclaimable slab (SUnreclaim) had grown 289MiB and 429MiB more than on the ext4 counterparts |
| Cannot create a container from an image with 100 layers | erofs blobs compressed with lz4hc or zstd, compressed cache | For NeMo, container creation failed with `mount options is too long`, on the CRI path as well. vLLM, with 37 layers, succeeded; I did not determine the layer count at which failures start |
| kubelet image disk accounting larger than actual | erofs pre-converted cache (`layer_content_caches`) | kubelet imageFs usedBytes was 80GB, while actual usage of the working disk was 0.9GB (3 runs). This is because cache blobs on another disk are counted in snapshot usage. Image GC is based on the free space of the working disk, so it did not run, and the cache disk is not subject to kubelet GC |

## Preliminary measurement of the next version (containerd main, before 2.5)

erofs unpack of vLLM was slow in containerd 2.4.1 because mkfs.erofs 1.9.4 took
a long time to process 70,651 entries packed into a single directory. From
containerd 2.5 (as of December 2026, planned for 2027-01-06), however, the default way to build erofs
layers changes from mkfs.erofs to a Go converter inside containerd (go-erofs)
(#13589). It is not released yet, but to check early whether this change removes
the vLLM delay, I measured erofs alone again on main (commit 9f3f084b43b2,
2026-12-01). These are not release results, so 2.5.0 may give different results;
if I measure again with 2.5.0, I will update this section.

- I compared 3 conditions: official 2.4.1 (mkfs.erofs 1.9.4), main with this
  study's existing settings unchanged (`mkfs_options` is set, so mkfs.erofs is
  used), and main with `mkfs_options` removed (Go converter, the main default).
  Each condition ran 5 rounds on the same node on the same night (2026-12-02,
  all 60 cells succeeded), and I verified that each condition behaved as
  intended by checking whether an mkfs.erofs process ran during the pull.
- With mkfs.erofs, main matched 2.4.1 within 2% on unpack and containerd CPU.

| Image | Metric | 2.4.1 | main + mkfs.erofs | main + Go converter |
|---|---|---|---|---|
| CUDA | Unpack (s) | 21.7 | 21.9 | 25.8 |
| CUDA | containerd CPU (s) | 25.6 | 26.0 | 25.2 |
| CUDA | Memory consumption during unpack (GiB) | 0.54 | 0.59 | 0.04 |
| vLLM | Unpack (s) | 113.5 | 114.5 | 101.1 |
| vLLM | containerd CPU (s) | 133.5 | 134.7 | 88.4 |
| vLLM | Memory consumption during unpack (GiB) | 0.48 | 0.46 | 0.17 |
| NeMo | Unpack (s) | 118.9 | 120.5 | 142.6 |
| NeMo | containerd CPU (s) | 143.7 | 145.9 | 131.2 |
| NeMo | Memory consumption during unpack (GiB) | 0.25 | 0.31 | 0.23 |

- With the Go converter, vLLM unpack was 12% shorter and containerd CPU 34%
  lower than main + mkfs.erofs. Measuring the converter alone on a synthetic tar, 70,651 entries in a
  single directory took 0.66s, and the same entries split across 70 directories
  took 0.63s (M4 Pro host, minimum of 3 runs). The same test with mkfs.erofs
  (2026-10-12, measurement VM) gave 29.7s vs 0.28s, which shows that the Go
  converter barely slows down even when entries pile up in one directory.
- CUDA and NeMo unpack, on the other hand, became 18% longer than with main +
  mkfs.erofs. containerd CPU
  stayed the same or dropped while only unpack time grew; I did not determine
  the cause.
- Disk usage was the same across the 3 conditions, and container start was
  within 4%. CUDA library reads were 12% longer with the Go converter with no
  overlap in round ranges, but vLLM and NeMo reads had overlapping ranges.
  However, library reads also differed by up to 12% between the 2 conditions
  that used mkfs.erofs, so I did not attribute this difference to the converter.
- Note that setting `mkfs_options` or enabling `use_mkfs` makes main use
  mkfs.erofs as well (`plugins/diff/erofs/plugin/plugin.go`). This includes
  `-T0 --mkfs-time`, which the containerd docs recommend for reproducible
  builds.
- overlayfs was not measured on this night, so the table has no ratios against
  it. On the night of December 4\~5 I measured the Go converter together with
  overlayfs on 2.4.1. With gzip images, erofs built by the Go converter took
  4\~16% longer to unpack than overlayfs (see the table in "zstd layers and
  parallel unpack").
- In the December 4\~5 measurement ("zstd layers and parallel unpack"), I also ran the Go converter on the zstd images for 5 runs. Against
  mkfs.erofs on 2.4.1 measured the same night, vLLM unpack was 16% shorter with gzip and 33% shorter with zstd, while CUDA was 9\~10% and
  NeMo 16\~22% longer, the same direction as the December 2 measurement. Memory consumed during unpack was 0.01\~0.20GiB for CUDA and vLLM,
  less than with mkfs.erofs (0.48\~0.64GiB), while for NeMo it was 0.22\~0.26GiB against 0.24\~0.29GiB with overlapping round ranges.

## zstd layers and parallel unpack (2026-12-04~05, 5 runs)

Some say erofs is very efficient at extracting large layers of several GB. In this study, however, much of the unpack time is gzip
decompression, which costs every snapshotter the same, so that difference could have been hidden. I therefore recompressed the layers of
the same images with zstd, which is cheaper to decompress, and compared 5 snapshotters. On the same night I also measured two other ways to
shorten unpack: containerd's parallel unpack and images whose layers are merged into 1.

- I used the containerd 2.4.1 release binary, and erofs keeps the same mkfs.erofs 1.9.4 settings as before. For the zstd images, each
  layer was decompressed from gzip and recompressed with zstd level 3; the unpacked tar is the same, so the diff_ids in the config are
  unchanged (`harness/zstd_convert.py`). Compressed sizes went from 4.90GB to 4.54GB for CUDA, 10.65GB to 8.39GB for vLLM, and 20.03GB
  to 17.96GB for NeMo. The single-layer images pack the file system seen with all layers stacked into 1 tar compressed with zstd level 3
  (`harness/flat_zst.sh`).
- The 18 conditions are gzip and zstd for 5 snapshotters (overlayfs, erofs, devmapper, blockfile, zfs), parallel unpack for overlayfs and
  erofs (`max_concurrent_unpacks` 4, gzip and zstd), single-layer zstd images (overlayfs, erofs), and the Go converter of containerd main
  (gzip and zstd, see "Preliminary measurement of the next version"). I ran 5 rounds from 2026-12-04 19:11 to 12-05 12:49, rotating the
  order each round, and all 360 cells succeeded without retries.
- All values in this section come from 1 VM on a laptop, where the implementation
  built into containerd decompressed gzip (see "Node and versions"). On a node
  with igzip or unpigz installed, gzip unpack can be shorter, so switching to
  zstd may save less than it did here. I did not measure that case.
- This replaces the preliminary 3-run measurement of overlayfs and erofs from the morning of December 4, and the direction is the same
  (zstd shortened unpack by 46\~51% on overlayfs and 30\~48% on erofs then).

The table below shows unpack time when switching from the gzip image to the zstd image (median of 5 runs).

| Image | overlayfs | erofs | devmapper | blockfile | zfs |
|---|---|---|---|---|---|
| CUDA | 21.9s to 10.1s | 21.2s to 10.6s | 27.7s to 16.2s | 25.4s to 14.4s | 22.9s to 11.6s |
| vLLM | 76.9s to 34.5s | 106.3s to 73.1s | 93.0s to 52.6s | 83.8s to 43.2s | 81.8s to 39.4s |
| NeMo | 122.5s to 67.2s | 110.3s to 60.0s | 174.4s to 123.9s | 147.1s to 90.9s | 137.9s to 80.9s |

- Switching to zstd shortened unpack by 29\~55% on all 5 snapshotters (overlayfs 45\~55%, erofs 31\~50%, devmapper 29\~43%, blockfile 38\~48%,
  zfs 41\~52%). Download was 19\~24% shorter for vLLM and 8\~10% for NeMo, while for CUDA only devmapper (13%) had non-overlapping round ranges and the other 4 (6\~9%) overlapped (the compressed size was 7\~21% smaller).
- The order of the snapshotters stayed almost the same with zstd. The unpack difference of erofs against overlayfs, with gzip measured the same night, is -3% for CUDA, +38% for
  vLLM, and -10% for NeMo with gzip, and +4%, +112%, and -11% with zstd. erofs was still about 10% faster on NeMo, and cutting the
  decompression cost did not widen that gap. For vLLM, zstd saved 42.4s on overlayfs but 33.2s on erofs, so the gap grew from 29.4s to
  38.6s. On the same night the Go converter was 17.1s (gzip) and 24.3s (zstd) faster than mkfs.erofs, so the cost of mkfs.erofs handling
  the entries crowded into one directory appears to show up more with zstd; I did not confirm the cause.

The table below compares the Go converter of containerd main (commit 9f3f084b43b2), measured on the same night, with containerd 2.4.1. The
values are unpack times in seconds (median of 5 runs, parallel unpack at its default of 1).

| Image | Compression | overlayfs (2.4.1) | erofs (2.4.1, mkfs.erofs) | erofs (main, Go converter) | erofs on main against overlayfs on 2.4.1 |
|---|---|---|---|---|---|
| CUDA | gzip | 21.9 | 21.2 | 23.0 | +5% |
| CUDA | zstd | 10.1 | 10.6 | 11.7 | +15% |
| vLLM | gzip | 76.9 | 106.3 | 89.1 | +16% |
| vLLM | zstd | 34.5 | 73.1 | 48.8 | +42% |
| NeMo | gzip | 122.5 | 110.3 | 127.5 | +4% |
| NeMo | zstd | 67.2 | 60.0 | 73.2 | +9% |

- With gzip, the Go converter narrowed the gap on vLLM from 38% to 16%, but erofs took 4\~16% longer than overlayfs on 2.4.1 for all three
  images, with no overlap in round ranges. Only the vLLM difference meets the "distinct" criterion of this README ("Reading the numbers"),
  because CUDA (+4.9%) and NeMo (+4.1%) are below 5%. On CUDA and NeMo, erofs was shorter than overlayfs on 2.4.1 and became longer on main.
- With zstd, the median was also longer for all three images (9\~42%). On NeMo, however, the round ranges overlapped (65.4\~79.5s on main and
  66.4\~68.7s on overlayfs).
- I did not measure overlayfs on main, so this comparison also includes any difference between the two containerd versions. It is one commit
  from before the release, and 2.5.0 may give different results.

The table below shows unpack time and containerd CPU with parallel unpack (`max_concurrent_unpacks` 4) enabled (median of 5 runs).

| Image | Item | default (gzip) | parallel unpack (gzip) | zstd | zstd and parallel unpack |
|---|---|---|---|---|---|
| CUDA | overlayfs unpack (s) | 21.9 | 12.1 | 10.1 | 5.8 |
| CUDA | overlayfs containerd CPU (s) | 23.3 | 23.9 | 12.4 | 13.4 |
| vLLM | overlayfs unpack (s) | 76.9 | 52.7 | 34.5 | 25.4 |
| vLLM | overlayfs containerd CPU (s) | 83.4 | 86.8 | 42.9 | 45.4 |
| NeMo | overlayfs unpack (s) | 122.5 | 50.2 | 67.2 | 37.2 |
| NeMo | overlayfs containerd CPU (s) | 131.4 | 145.3 | 78.1 | 89.2 |
| CUDA | erofs unpack (s) | 21.2 | 11.6 | 10.6 | 7.4 |
| CUDA | erofs containerd CPU (s) | 24.5 | 28.0 | 15.6 | 20.4 |
| vLLM | erofs unpack (s) | 106.3 | 86.6 | 73.1 | 65.5 |
| vLLM | erofs containerd CPU (s) | 120.1 | 128.8 | 91.4 | 100.9 |
| NeMo | erofs unpack (s) | 110.3 | 45.0 | 60.0 | 33.1 |
| NeMo | erofs containerd CPU (s) | 126.3 | 154.8 | 85.2 | 114.0 |

- Parallel unpack shortened unpack by 31\~59% on overlayfs and 18\~59% on erofs with gzip, and by 26\~45% and 10\~45% with zstd. It helped
  most on NeMo, which has 100 layers. Download time did not change.
- Parallel unpack is a transfer plugin setting (`max_concurrent_unpacks` under `[plugins."io.containerd.transfer.v1.local"]`, default 1)
  that runs decompression and extraction for up to N layers at once. It works only when the snapshotter supports rebase, so in 2.4.1 it
  applies to overlayfs (except inside a user namespace) and erofs, while devmapper, blockfile, and zfs extract in order. It also applies
  only when CRI pulls through the transfer service (`use_local_image_pull = false`, the default).
- With zstd and parallel unpack together, overlayfs unpack was 67~74% shorter than the gzip default (CUDA 21.9s to 5.8s, vLLM 76.9s to
  25.4s, NeMo 122.5s to 37.2s).
- In exchange, containerd CPU grew by 2\~14% on overlayfs and 7\~34% on erofs. Memory consumed during unpack changed by at most 0.11GiB
  (the largest was overlayfs zstd NeMo, 0.17GiB to 0.27GiB).
- Single-layer zstd images unpacked 12~19% faster than the multi-layer zstd images (only erofs vLLM was 2% slower). vLLM and NeMo also
  used less disk (on overlayfs, vLLM 24.88GB to 23.78GB, NeMo 46.66GB to 42.05GB), which appears to be because files deleted or
  overwritten by upper layers drop out when the layers are merged. NeMo's compressed size also dropped from 17.96GB to 16.39GB (-9%),
  and that is part of its shorter unpack. In exchange, on erofs torch reads grew from 0.48s to 0.68s for vLLM and from 0.54s to 1.03s for NeMo, and memory
  consumed during unpack for NeMo grew from 0.17GiB to 0.47GiB on overlayfs and from 0.24GiB to 0.40GiB on erofs. A single-layer image, however, shares no layers with other images, and I did not measure how
  much more a node pulls when several images use the same base image.

## Measurement conditions

### Snapshotters and settings

For each condition, I created a fresh containerd working disk and reformatted
the snapshotter disk (120GiB VDI, VirtualBox Disk Image).
`harness/snap2-mode.sh` generates the config file and `harness/snap2-disk.sh`
prepares the disks.

| Condition | Form layers take | Snapshotter disk | Settings |
|---|---|---|---|
| overlayfs | A directory per layer | ext4 | Defaults |
| erofs | An erofs image file per layer | ext4 | Native conversion (`enable_tar_index = false`), no compression, no pre-converted cache, no integrity, `set_immutable = false` |
| devmapper | ext4 on a thin device per snapshot | dm thin-pool (64KiB data blocks) | `base_image_size = "64GB"`, pool built with the development example values in the containerd docs (data block 128 sectors, low water mark 32,768 blocks) plus `skip_block_zeroing` |
| blockfile | ext4 on a block file per snapshot, loop mount | xfs (`reflink=1`) | `scratch_file` 64GiB, `fs_type = "ext4"` |
| zfs | Dataset snapshot | zfs pool | `compression=on` (lz4), default ARC cap (15.5GB) |

A configuration variant is a condition that changes a single thing from its base
configuration.

| Variant | Base | Change |
|---|---|---|
| zfs-arc4g | zfs | ARC cap 4GiB (`zfs_arc_max`, set before creating the pool) |
| overlayfs-xfs | overlayfs | Snapshotter disk changed to xfs (`reflink=1`, `ftype=1`) |
| overlayfs-btrfs | overlayfs | Snapshotter disk changed to btrfs |
| devmapper-xfs | devmapper | Thin device filesystem changed to xfs (`fs_type = "xfs"`) |
| devmapper-bs512 | devmapper | Data block 512KiB (1,024 sectors). dm thin device read_ahead during measurement: 128KiB on the 64KiB pool, 1,024KiB on the 512KiB pool (the kernel sets it to 2x the block size, minimum 128KiB) |
| devmapper-bs128, bs256, bs1024 | devmapper | Data block 128KiB, 256KiB, 1,024KiB (measured 2026-10-28). read_ahead 256, 512, 2,048KiB |
| devmapper-bs512-ra128 | devmapper-bs512 | Only the dm thin device read_ahead fixed at 128KiB (udev rule, measured 2026-10-28, 10-29) |
| devmapper-bs64-ra1024, bs64-ra8192 | devmapper | Only the dm thin device read_ahead fixed at 1,024KiB, 8,192KiB (udev rule, measured 2026-10-29) |
| devmapper-bs512-ra8192 | devmapper-bs512 | Only the dm thin device read_ahead fixed at 8,192KiB (measured 2026-10-29) |
| devmapper-bs1024-ra128 | devmapper-bs1024 | Only the dm thin device read_ahead fixed at 128KiB (measured 2026-10-29) |
| devmapper-bs128-ra128, bs128-ra1024, bs128-ra8192 | devmapper-bs128 | dm thin device read_ahead fixed at 128, 1,024, 8,192KiB (udev rule, measured 2026-10-30) |
| devmapper-bs256-ra128, bs256-ra1024, bs256-ra8192 | devmapper-bs256 | Same method (measured 2026-10-30) |
| devmapper-bs1024-ra1024, bs1024-ra8192 | devmapper-bs1024 | dm thin device read_ahead fixed at 1,024, 8,192KiB (measured 2026-10-30) |

`max_concurrent_unpacks` is 1 in every condition except the parallel unpack conditions in "zstd layers and parallel unpack". For snapshotters other than
overlayfs and erofs, CRI pull works only after that snapshotter is added to
`unpack_config` in the transfer settings (the 2.4.1 default lists only overlayfs
and erofs).

btrfs and native were dropped in the 1st-pass screening (2026-10-20)
("Snapshotters dropped in screening" below), and I did not measure
fuse-overlayfs or the lazy loading snapshotters (stargz, Nydus, SOCI,
overlaybd).

### Images

I pushed linux/arm64 images to a registry VM (distribution 3.1.2) on the same
host and pulled them from there.

| Image | Compressed size | Unpacked size | Layers | Files | digest |
|---|---|---|---|---|---|
| `nvidia/cuda:13.3.1-cudnn-devel-ubuntu24.04` | 4.9GB | 8.6GB | 15 | 12,497 | `sha256:454c5abac63041826f6d4490f6f95ffebc8fc41f8e14e9eecebf9a532526540a` |
| `vllm/vllm-openai:v0.29.0-cu129` | 10.7GB | 24.5GB | 37 | 171,722 | `sha256:31caef6cba711dd69656afe988b8e85f976cd866061964489543f73bddd6bead` |
| `nvcr.io/nvidia/nemo:26.08` | 20.0GB | 45.1GB | 100 | 499,263 | `sha256:a46bd8bfc26931af823c13ae1a33549400793c767f299330fca3107394c0f036` |
| `nginx:alpine` (control, not used in the analysis) | 0.03GB | 0.1GB | 8 | 989 | `sha256:84dd96a0337ae0f15be81afa8c6bd99d06a514a2ab71a1503aba91ce4392ecc2` |

The images do not include model weights.

### Node and versions

| Item | Value |
|---|---|
| Host | MacBook Pro M4 Pro 48GB, built-in SSD, VirtualBox |
| Measurement node | Ubuntu 24.04.5 arm64, 8 vCPU, 16GB, kernel 7.0.0-38-generic (HWE) |
| Runtime | containerd 2.4.1 official binary, runc 1.5.2, crictl 1.37.0, erofs-utils 1.9.4, zfs kernel module 2.4.1 (userspace tools 2.2.2) |
| gzip decompression | The Go implementation built into containerd (klauspost/compress 1.20.0). containerd 2.4.1 looks for igzip, then unpigz, and uses the built-in one when neither is there. The measurement node had neither (checked 2026-10-14 and 2026-12-29) |
| Kubernetes | 1 control plane, 1 worker (same spec and runtime as the measurement node), kubelet 1.37.0 |
| amd64 check | GCP n2-standard-8 (8 vCPU, 32GB), kernel 7.0.0-1014-gcp. Disk: pd-ssd for the page cache and Apptainer checks, pd-balanced for the pulls over a real network |

containerd 2.4.2 (2026-10-13) has no changes to snapshotters or unpack (checked
against the release notes). 2.4.3 (2026-12-03), released after the measurement,
fixes pulls being cancelled for no progress during unpack (#14618, "CRI cancels
the pull" in "Failures and measured risks") and adds the erofs
`fsync_on_commit` option (#14366, disabled by default). I did not measure again
on 2.4.3. Its image pull memory fix (#14342) changes the stage
of fetching from the registry, which is outside the measured scope, and the
erofs change in 2.5 is covered in the "Preliminary measurement of the next
version" section.

### Cell procedure and metrics

Each round measured the 10 conditions once each, and the condition order rotated
by 1 position every round, for 5 rounds in total. The metrics measured for each
image, in order, are as follows.

| Metric | Definition |
|---|---|
| Download | Time to fetch only the content with `ctr content fetch` from a cold state |
| Unpack | `crictl pull` time after the content is already fetched (at most 1,505 bytes received during this stage) |
| containerd CPU | containerd cgroup CPU time during the unpack stage |
| Memory consumption | MemAvailable just before unpack (after the download finished) minus its minimum during unpack (0.5-second samples) |
| Disk | Device-level usage of the snapshotter disk: df for ext4, xfs, btrfs; the pool's used for zfs; used thin-pool data blocks x block size for devmapper |
| Start | `ctr run --rm <image> true` time after dropping the page cache |
| Library read | Time to read all files under `/usr/local/cuda/targets/*/lib` in a new container after dropping the page cache (CUDA 4.56GB) |
| torch read | Time to read all files under `dist-packages/torch` the same way (vLLM, NeMo) |
| import torch | `python3 -c "import torch"` time, measured the same way |
| Delete | Time for `crictl rmi` and `ctr images rm` |

For zfs, I emptied the ARC by exporting and importing the pool every time before
running a read container. I also confirmed from the bytes read from the device
during the read stage that every condition was a cold read (zfs reads the
compressed size).

## Results

Table values are the median of 5 rounds (minimum~maximum); a cell with no range
means all round values were identical at that precision. Configuration variants
are covered separately in the "Configuration variants" section below.

### Unpack, download, containerd CPU (seconds)

| Metric | Image | overlayfs | erofs | devmapper | blockfile | zfs |
|---|---|---|---|---|---|---|
| Unpack | CUDA | 22.9 (21.9~23.6) | 21.9 (21.2~22.1) | 28.2 (27.8~28.3) | 27.1 (25.7~27.3) | 23.4 (23.1~23.5) |
| Unpack | vLLM | 81.1 (79.2~85.8) | 109.8 (108.1~113.8) | 96.3 (94.1~97.2) | 87.5 (85.5~89.4) | 85.7 (84.5~86.7) |
| Unpack | NeMo | 128.0 (123.1~130.9) | 112.8 (110.7~113.7) | 182.1 (173.4~184.3) | 150.6 (148.3~153.1) | 141.8 (141.7~143.2) |
| Download | CUDA | 52.9 (44.9~55.4) | 52.4 (48.2~57.5) | 56.4 (51.7~57.1) | 55.5 (49.6~56.3) | 56.0 (51.9~57.9) |
| Download | vLLM | 114.3 (108.7~124.9) | 118.7 (106.6~123.8) | 118.6 (111.8~122.1) | 116.6 (107.5~120.2) | 115.5 (104.9~125.0) |
| Download | NeMo | 243.1 (236.2~248.8) | 245.8 (239.5~251.7) | 248.3 (237.2~248.7) | 246.4 (244.1~249.5) | 248.4 (237.4~252.9) |
| containerd CPU | CUDA | 24.4 (23.5~25.2) | 25.8 (24.8~26.0) | 24.3 (24.1~24.7) | 24.8 (24.2~24.9) | 23.6 (23.2~23.6) |
| containerd CPU | vLLM | 88.1 (86.1~94.1) | 126.6 (123.4~133.2) | 89.2 (86.4~89.8) | 85.5 (84.8~85.9) | 88.4 (87.6~89.2) |
| containerd CPU | NeMo | 138.2 (132.3~140.5) | 131.9 (128.1~134.7) | 142.3 (137.5~142.9) | 136.3 (135.6~137.0) | 142.8 (142.4~143.9) |

- Download comes from the same registry in every condition, so differences
  between conditions fall within the round ranges.
- devmapper and blockfile use the same containerd CPU as overlayfs (±3%) but
  take longer to unpack.
- erofs on vLLM is long in both unpack time and containerd CPU time. One vLLM
  layer (5.97GB compressed) holds 70,651 flashinfer kernel files in a single
  directory, and mkfs.erofs 1.9.4 scans that directory from the start every time
  it adds an entry. In a synthetic test, 70,000 entries in one directory took
  29.7s, and splitting them across 70 directories took 0.28s (2026-10-12). The
  amd64 image and vLLM v0.30.0 have the same directory.
- In the benchmark in the containerd documentation (containerd 2.2.1, x86_64),
  erofs was faster on vLLM 0.17.1 as well. On 2026-12-30 I measured vLLM 0.17.1
  and 0.29.0 5 times each in the environment of this study. Compared with
  overlayfs, erofs unpacked 0.17.1 in 7.6% less time and 0.29.0 in 28.6% more
  time. The unpack time of erofs can therefore differ with the vLLM version you
  use.

### Memory consumption during unpack (GiB)

| Image | overlayfs | erofs | devmapper | blockfile | zfs |
|---|---|---|---|---|---|
| CUDA | 0.09 (0.06~0.13) | 0.54 (0.44~0.59) | 0.04 (0.01~0.07) | 0.06 (0.03~0.09) | 6.01 (5.83~6.25) |
| vLLM | 0.13 (0.07~0.29) | 0.42 (0.37~0.52) | 0.16 (0.15~0.17) | 0.10 (0.03~0.11) | 12.55 (12.36~12.80) |
| NeMo | 0.12 (0.10~0.14) | 0.28 (0.21~0.34) | 0.20 (0.15~0.21) | 0.11 (0.09~0.14) | 12.93 (12.89~13.02) |

Because this is computed from MemAvailable, memory the kernel can reclaim, such
as the zfs ARC, also counts as consumption.

### Disk and inodes

| Metric | Image | overlayfs | erofs | devmapper | blockfile | zfs |
|---|---|---|---|---|---|---|
| Disk (GB) | CUDA | 8.65 | 8.65 | 10.32 | 8.70 | 5.73 |
| Disk (GB) | vLLM | 24.88 | 24.83 | 26.81 | 25.16 | 14.19 |
| Disk (GB) | NeMo | 46.66 | 46.44 | 49.25 | 47.57 | 25.34 |
| Snapshotter disk inodes | NeMo | 567,628 | 514 | Not measured | 108 | 7 |

- Differences between rounds are 0.05GB or less.
- The zfs compression ratio is 1.50x for CUDA and 1.85x for vLLM and NeMo.
- inodes is the number of inodes in use on the snapshotter disk. devmapper was
  not counted because its snapshots live inside thin devices, and the zfs value
  is per dataset.

### Container start (seconds)

| Image | overlayfs | erofs | devmapper | blockfile | zfs |
|---|---|---|---|---|---|
| CUDA | 1.18 (1.16~1.19) | 1.18 (1.17~1.20) | 1.24 (1.21~1.26) | 1.21 (1.21~1.22) | 1.21 (1.20~1.23) |
| vLLM | 1.20 (1.18~1.30) | 1.22 (1.19~1.22) | 1.25 (1.23~1.32) | 1.29 (1.29~1.36) | 1.23 (1.20~1.23) |
| NeMo | 1.29 (1.27~1.30) | 1.28 (1.26~1.28) | 1.30 (1.28~1.34) | 1.58 (1.54~1.62) | 1.23 (1.21~1.23) |

### Reads while running (seconds)

| Read | Image | overlayfs | erofs | devmapper | blockfile | zfs |
|---|---|---|---|---|---|---|
| Library | CUDA | 1.46 (1.40~1.58) | 1.47 (1.40~1.50) | 3.84 (3.71~3.88) | 1.54 (1.44~1.74) | 1.41 (1.37~1.43) |
| Library | vLLM | 0.80 (0.80~1.56) | 0.79 (0.77~0.89) | 2.19 (2.10~2.25) | 0.82 (0.82~0.83) | 0.72 (0.70~0.79) |
| Library | NeMo | 0.81 (0.79~0.82) | 0.77 (0.77~0.79) | 2.18 (2.15~2.34) | 0.89 (0.84~1.00) | 0.81 (0.78~0.84) |
| torch | vLLM | 1.96 (1.90~2.00) | 0.50 (0.48~0.52) | 3.00 (2.86~3.39) | 1.19\~1.30 (2 rounds), 1.61\~1.67 (3 rounds) | 2.59 (2.58~2.65) |
| torch | NeMo | 2.30 (2.28~2.47) | 0.55 (0.55~0.56) | 3.61 (3.45~3.87) | 1.42\~1.56 (3 rounds), 1.90\~1.94 (2 rounds) | 3.35 (3.30~3.49) |
| import torch | vLLM | 2.35 (2.33~2.36) | 2.38 (2.38~2.42) | 3.14 (3.04~3.35) | 2.48 (2.45~2.57) | 2.94 (2.92~2.94) |
| import torch | NeMo | 1.97 (1.96~2.00) | 1.85 (1.84~1.95) | 2.65 (2.54~2.76) | 2.08 (2.03~2.17) | 2.41 (2.39~2.43) |

The table below shows the number of read requests sent to the snapshotter device
(sdd) during the read stage; size per request is bytes read divided by the
request count.

| Condition | CUDA library requests | Per request | vLLM torch requests | Per request | read_ahead of the container rootfs device |
|---|---|---|---|---|---|
| overlayfs | 1,448 | 3,072KiB | 13,380 | 93KiB | overlay (sdd 8,192KiB) |
| erofs | 1,238 | 3,604KiB | 694 | 1,805KiB | overlay (sdd 8,192KiB) |
| devmapper | 70,543 | 63KiB | 32,763 | 38KiB | dm thin 128KiB |
| blockfile | 1,589 | 2,875KiB | 6,238 | 212KiB | loop |
| zfs | 4,158 | 780KiB | 13,999 | 60KiB | zfs |
| devmapper-bs512 | 9,537 | 467KiB | 16,513 | 76KiB | dm thin 1,024KiB |

- devmapper's roughly 70,500 CUDA library requests are close to 4.56GB divided
  by 64KiB (about 69,500).
- In the 2026-10-29\~30 measurement (5 rounds), raising only the read_ahead of
  the 64KiB pool to 1,024KiB and 8,192KiB left the request count (about
  70,100\~70,600) and size per request (63KiB) unchanged, but library reads
  dropped from 3.80s to 2.09s and 2.31s. The 512KiB pool (read_ahead 1,024KiB)
  on the same night had about 1/7 the requests (9,534) and took 1.05s.
  Conversely, in the 2026-10-28 measurement, fixing only the read_ahead of the
  512KiB pool at 128KiB made it not distinct from the 64KiB pool ("Configuration
  variants" section).
- On erofs, loop device reads during the torch stage are 0 and large requests
  reach sdd, a pattern consistent with erofs having the shortest torch reads.
  import torch, however, was similar to overlayfs.
- torch reads were generally shorter with fewer requests, but some pairs went
  the other way (zfs 13,999 requests 2.59s vs devmapper-bs512 16,513 requests
  2.13s).
- The 2 blockfile torch read values are both cold reads that read the same bytes
  from the device. The requests the loop device received (about 13,890) were the
  same every round, but the size of the sdd requests beneath it split between
  about 200KiB and about 400KiB depending on the round; I did not determine why.

### Image deletion (seconds)

| Image | overlayfs | erofs | devmapper | blockfile | zfs |
|---|---|---|---|---|---|
| CUDA | 0.28 (0.26~0.29) | 0.06 | 0.18 (0.15~0.20) | 0.05 | 0.56 (0.55~0.57) |
| vLLM | 2.69 (2.60~2.76) | 0.11 (0.10~0.11) | 0.31 (0.28~0.33) | 0.07 | 2.98 (2.97~3.12) |
| NeMo | 10.62 (9.97~11.08) | 0.17 | 0.81 (0.79~0.87) | 0.13 (0.12~0.14) | 3.38 (3.17~3.51) |

In every cell, 0 snapshots remained after deletion, and the next cell's cold
cleanup also found 0 left. For blockfile only, I also measured space at 30 and
120 seconds after deletion (late space reclamation in the "Failures and measured
risks" section).

### Configuration variants

Table values are median differences against the base configuration in the same
round. Images are in the order CUDA / vLLM / NeMo, and for torch read and
import, vLLM / NeMo. Bold cells meet the "distinct" criterion ("Reading the
numbers" below).

| Metric | zfs-arc4g | overlayfs-xfs | overlayfs-btrfs | devmapper-xfs | devmapper-bs512 |
|---|---|---|---|---|---|
| Base | zfs | overlayfs | overlayfs | devmapper | devmapper |
| Unpack | 0 / -1 / 0% | -1 / +1 / +1% | +3 / +7 / **+12%** | +1 / -1 / **+6%** | -2 / -4 / -1% |
| Memory consumption (GiB) | **-1.60 / -8.10 / -8.67** | -0.04 / **+0.19** / **+0.56** | -0.01 / 0.00 / +0.05 | +0.09 / **+0.24** / **+0.43** | -0.03 / 0.00 / -0.03 |
| Disk | 0 / 0 / 0% | 0 / +0.2 / +0.2% | +0.2 / +0.9 / +0.2% | **-14.3%** / -0.8 / -0.1% | **+1.1%** / +1.0 / **+2.2%** |
| Start | 0 / 0 / 0% | 0 / 0 / -4% | +1 / -1 / **-6%** | **+7 / +8 / +5%** | +1 / -1 / -1% |
| Library read | -3 / -5 / +1% | 0 / -1 / -3% | +4 / -2 / 0% | +2 / 0 / +2% | **-73 / -74 / -66%** |
| torch read | +1 / 0% | **-23 / -20%** | **-46 / -36%** | **-10 / -13%** | **-29 / -23%** |
| import torch | +1 / +1% | +1 / -1% | +4 / -1% | +1 / -2% | **-17 / -17%** |
| Delete | +2 / +2 / -1% | +2 / **+39** / +4% | -6 / **+11** / **-19%** | 0 / **+20** / **+48%** | -7 / -13 / **-18%** |

- zfs-arc4g changed only memory consumption.
- devmapper-bs512 is a condition where the data block and the dm device
  read_ahead change together. Its memory cost with 8 Kubernetes pods is in the
  "Failures and measured risks" section, and the 5 block sizes and the fixed
  read_ahead conditions are in the 3 subsections below.
- In the 2 xfs variants, unreclaimable slab (SUnreclaim) grew along with memory
  consumption. The allocating function for overlayfs-xfs is in the Limits
  section; I did not measure the allocation site for devmapper-xfs.

#### devmapper data block size and read_ahead (2026-10-28~29)

I measured conditions with 5 thin-pool data block sizes from 64KiB to 1,024KiB,
and a condition with only the dm device read_ahead on the 512KiB pool fixed at
128KiB by a udev rule, on the same night alongside overlayfs and the 64KiB pool
(7 conditions x 5 rounds, rotated by 1 position). The kernel sets the dm thin
device read_ahead to 2x the data block (minimum 128KiB), so in the block size
conditions read_ahead changes along with block size. Because this was measured
on a different night, I did not merge it into the table above; the medians for
overlayfs and the 64KiB pool are within 10% of the values there. Values are the
median of 5 rounds.

| Metric | overlayfs | 64KiB | 128KiB | 256KiB | 512KiB | 1,024KiB | 512KiB, read_ahead 128KiB |
|---|---|---|---|---|---|---|---|
| dm device read_ahead (KiB) | (sdd 8,192) | 128 | 256 | 512 | 1,024 | 2,048 | 128 |
| Library read CUDA (s) | 1.53 | 3.86 | 2.05 | 1.45 | 1.04 | 0.87 | 3.58 |
| Library read requests (CUDA) | 1,447 | 70,590 | 35,531 | 18,085 | 9,538 | 5,166 | 18,228 |
| Per request (KiB) | 3,074 | 63 | 125 | 246 | 467 | 863 | 244 |
| torch read vLLM (s) | 2.09 | 2.84 | 2.52 | 2.22 | 2.17 | 2.13 | 2.80 |
| import torch vLLM (s) | 2.39 | 3.13 | 2.89 | 2.72 | 2.63 | 2.53 | 2.98 |
| Device reads during import vLLM (GB) | 1.06 | 0.50 | 0.58 | 0.67 | 0.76 | 0.88 | 0.52 |
| Unpack NeMo (s) | 126.3 | 181.3 | 176.5 | 176.8 | 178.8 | 180.2 | 176.8 |
| Disk NeMo (GB) | 46.66 | 49.24 | 49.41 | 49.77 | 50.44 | 51.75 | 50.45 |

- Library read request counts were 700~1,000 higher than 4.56GB divided by the
  data block. Relative to the 64KiB pool, reads are -47% at 128KiB, -63% at
  256KiB, -73% at 512KiB, and -78% at 1,024KiB (CUDA), and 512KiB and 1,024KiB
  are not distinct from each other.
- From the 512KiB pool up, library reads were distinctly shorter than overlayfs
  on all 3 images (-32 / -31 / -23%). torch read and import, however, were
  longer than or equal to overlayfs even at 1,024KiB (torch vLLM +2%, NeMo
  +16%).
- With only read_ahead fixed at 128KiB on the 512KiB pool, the request count and
  size per request were almost the same as the 256KiB pool, but library reads
  were not distinct from the 64KiB pool (-5~-7%, ranges overlap). Why the size
  per request came out larger than read_ahead (128KiB) is noted under the block
  layer trace in the Limits section.
- The conditions that raise only the read_ahead of the 64KiB pool to 1,024KiB
  and 8,192KiB, and those that fix 8,192KiB on the 512KiB pool and 128KiB on the
  1,024KiB pool, are in the subsection below (2026-10-29~30, 5 rounds). The
  64KiB pool with 8,192KiB takes 2.31s, and the 512KiB pool with 8,192KiB 0.83s.
- Unpack was not distinct across block sizes, and NeMo disk usage is +0.3, +1.1,
  +2.4, +5.1% in order of block size.

The table below shows 8 Kubernetes pods measured on the same night (3 runs,
2026-10-29), using the same method as the "Kubernetes path" section below.

| Metric | overlayfs | 64KiB | 256KiB | 512KiB | 1,024KiB | 512KiB, read_ahead 128KiB |
|---|---|---|---|---|---|---|
| import median (s) | 2.93 (2.74~3.06) | 4.66 (4.59~5.13) | 4.08 (4.00~4.15) | 4.03 (3.92~4.18) | 4.28 (4.06~4.39) | 5.26 (4.88~5.34) |
| import per-pod range (s, 24 pods) | 2.31~3.18 | 4.41~5.40 | 3.88~4.32 | 3.73~4.24 | 3.68~4.59 | 4.77~5.50 |
| kubelet availableBytes (GB) | 12.54 | 11.03 | 9.92 | 9.18 | 8.35 | 11.03 |
| Sum of pod working sets (GB) | 3.41 | 5.01 | 6.12 | 6.85 | 7.64 | 5.01 |
| Node Cached (GB) | 1.58 | 3.37 | 4.47 | 5.21 | 6.01 | 3.38 |
| Kernel MemAvailable (GB) | 13.30 | 13.26 | 13.27 | 13.27 | 13.26 | 13.25 |
| Device reads during pod stage (GB) | 0.99 | 2.91 | 4.08 | 4.86 | 5.84 | 3.20 |

- In each condition, the drop in kubelet available memory, the rise in node
  Cached, and the rise in the pod working set sum were the same size, and kernel
  MemAvailable was the same across the 6 conditions.
- Before the pods were created, kubelet availableBytes was 15.96~16.18GB.

#### devmapper fixed read_ahead conditions (2026-10-29~30)

I measured conditions with the dm thin device read_ahead fixed by a udev rule at
128, 1,024, and 8,192KiB on the 64KiB and 512KiB pools, and a condition with
128KiB fixed on the 1,024KiB pool, on the same night alongside overlayfs and the
64KiB pool (8 conditions x 5 rounds, rotated by 1 position). Because this was
measured on a different night, I did not merge it into the table above; the
medians for overlayfs, the 64KiB pool, the 512KiB pool, and the 512KiB pool with
read_ahead 128KiB are within 10% of the subsection above (2026-10-28), except
vLLM deletion on the 512KiB pool (-13%). Values are the median of 5 rounds; in
the column names, KiB is the data block and read_ahead is the dm device value.

| Metric | overlayfs | 64KiB | 64KiB, read_ahead 1,024KiB | 64KiB, read_ahead 8,192KiB | 512KiB | 512KiB, read_ahead 128KiB | 512KiB, read_ahead 8,192KiB | 1,024KiB, read_ahead 128KiB |
|---|---|---|---|---|---|---|---|---|
| dm device read_ahead (KiB) | (sdd 8,192) | 128 | 1,024 | 8,192 | 1,024 | 128 | 8,192 | 128 |
| Library read CUDA (s) | 1.49 | 3.80 | 2.09 | 2.31 | 1.05 | 3.68 | 0.83 | 3.54 |
| Library read vLLM (s) | 0.81 | 2.20 | 1.18 | 1.30 | 0.55 | 2.12 | 0.45 | 2.18 |
| Library read NeMo (s) | 0.80 | 2.21 | 1.23 | 1.30 | 0.64 | 2.14 | 0.50 | 2.16 |
| Library read requests (CUDA) | 1,451 | 70,555 | 70,233 | 70,123 | 9,534 | 18,245 | 9,340 | 18,084 |
| Per request (KiB) | 3,066 | 63 | 63 | 63 | 467 | 244 | 477 | 246 |
| torch read vLLM (s) | 1.94 | 2.95 | 2.55 | 2.50 | 2.08 | 2.77 | 2.07 | 2.88 |
| import torch vLLM (s) | 2.34 | 3.10 | 2.68 | 2.65 | 2.58 | 2.98 | 2.39 | 3.03 |
| Device reads during import vLLM (GB) | 1.06 | 0.50 | 0.74 | 1.07 | 0.76 | 0.52 | 1.09 | 0.54 |
| Unpack NeMo (s) | 128.0 | 183.4 | 182.5 | 182.3 | 181.3 | 180.6 | 181.0 | 183.3 |
| Disk NeMo (GB) | 46.66 | 49.26 | 49.25 | 49.24 | 50.29 | 50.34 | 50.52 | 51.52 |

- Raising only read_ahead on the 64KiB pool left the request count and size per
  request unchanged, but library reads dropped by 45% at 1,024KiB and 39% at
  8,192KiB (CUDA). 8,192KiB, however, took longer than 1,024KiB (CUDA, vLLM
  +10%, distinct; NeMo +5%, ranges overlap), and the 2 conditions were both
  41~63% slower than overlayfs on the same night. NeMo import torch (2.49s vs
  2.25s, ranges overlap) and pod import in the Kubernetes table below were also
  longer at 8,192KiB than at 1,024KiB.
- The 512KiB pool takes 3.68, 1.05, and 0.83s at read_ahead 128, 1,024, and
  8,192KiB. 8,192KiB was 19\~21% shorter than 1,024KiB and 37\~45% shorter than
  overlayfs (distinct). torch reads, however, were longer than overlayfs even at
  8,192KiB (vLLM +7%, distinct; NeMo +10%, ranges overlap).
- At read_ahead 128KiB, library reads on the 64KiB, 512KiB, and 1,024KiB pools
  are within 10% of each other (CUDA 3.80, 3.68, 3.54s). Only the 1,024KiB pool
  on CUDA, at -7%, missed overlapping the range by 0.002s; vLLM and NeMo are
  -1~-2%. The 512KiB and 1,024KiB pools had the same request count (18,245,
  18,084) and size per request (244KiB, 246KiB).
- For pairs with the same read_ahead, library reads on the 64KiB pool take
  1.9\~2.1x (1,024KiB) and 2.6\~2.9x (8,192KiB) those of the 512KiB pool (3
  images).
- Device reads during import split by read_ahead: 0.50\~0.54GB at 128KiB,
  0.74\~0.76GB at 1,024KiB, and 1.07\~1.09GB at 8,192KiB. Within the same
  read_ahead, the difference by block size is within 0.04GB.
- Unpack was within 4% across the 7 devmapper conditions, and NeMo disk usage
  followed block size only (3 conditions on the 64KiB pool 49.24\~49.26GB, 3
  conditions on the 512KiB pool 50.29\~50.52GB, the 1,024KiB pool 51.52GB).

The table below shows 8 Kubernetes pods measured on the same night (3 runs,
2026-10-30). The 512KiB pool with read_ahead 128KiB is not in this measurement;
it is in the subsection above.

| Metric | overlayfs | 64KiB | 64KiB, read_ahead 1,024KiB | 64KiB, read_ahead 8,192KiB | 512KiB | 512KiB, read_ahead 8,192KiB | 1,024KiB, read_ahead 128KiB |
|---|---|---|---|---|---|---|---|
| import median (s) | 2.88 (2.72~3.10) | 5.05 (4.86~5.36) | 5.04 (4.91~5.24) | 6.78 (6.53~6.89) | 3.99 (3.98~4.38) | 4.57 (4.31~4.73) | 4.61 (4.56~4.62) |
| import per-pod range (s, 24 pods) | 2.26~3.28 | 4.64~5.54 | 4.18~5.46 | 5.31~7.13 | 3.75~4.44 | 3.75~4.94 | 4.40~4.82 |
| kubelet availableBytes (GB) | 12.52 | 11.01 | 9.20 | 6.10 | 9.20 | 6.05 | 10.98 |
| Sum of pod working sets (GB) | 3.42 | 5.01 | 6.84 | 9.94 | 6.84 | 9.93 | 5.01 |
| Node Cached (GB) | 1.60 | 3.37 | 5.20 | 8.30 | 5.23 | 8.33 | 3.40 |
| Kernel MemAvailable (GB) | 13.30 | 13.25 | 13.28 | 13.24 | 13.24 | 13.21 | 13.25 |
| Device reads during pod stage (GB) | 1.00 | 2.94 | 4.78 | 7.88 | 4.89 | 8.04 | 3.30 |

- Compared with the 64KiB pool, kubelet available memory was lower by 1.80GB and
  1.81GB for the 2 conditions at read_ahead 1,024KiB, by 4.90GB and 4.95GB for
  the 2 conditions at 8,192KiB, and by 0.03GB for the 1,024KiB pool with 128KiB.
  Pairs with the same read_ahead are within 0.06GB regardless of block size. The
  rise in node Cached and in the pod working set sum was the same size in each
  condition, and kernel MemAvailable was 13.21~13.30GB across the 7 conditions.
- Pod import on the 64KiB pool with read_ahead 8,192KiB was 6.78s, longer than
  the 64KiB pool (5.05s) with no overlap in ranges. The 64KiB pool with
  read_ahead 1,024KiB, by contrast, overlaps with the 64KiB pool. The 2
  conditions on the 512KiB pool and the 1,024KiB pool with 128KiB were shorter
  than the 64KiB pool with no overlap.
- Device reads during the pod stage were higher with a larger read_ahead. The
  1,024KiB pool with 128KiB read 0.36GB more than the 64KiB pool, yet kubelet
  available memory differed by 0.03GB (the same pattern as the 512KiB pool with
  128KiB in the subsection above).
- Before the pods were created, kubelet availableBytes was 15.94\~16.18GB. The
  64KiB pool import on this night (5.05s) was 7\~9% longer than on 2026-10-27
  (4.71s) and 10-29 (4.66s), and kubelet available memory for the 3 conditions
  shared with 10-29 (overlayfs, 64KiB, 512KiB) was within 0.03GB.

#### devmapper read_ahead grid (2026-10-30~31)

I measured 8 conditions with the dm thin device read_ahead fixed by a udev rule
at 128, 1,024, and 8,192KiB on the 128KiB, 256KiB, and 1,024KiB pools, on the
same night alongside overlayfs, the 64KiB pool, and the 512KiB pool (11
conditions x 5 rounds, rotated by 1 position). Because this was measured on a
different night, I did not merge it into the table above; the medians for
overlayfs, the 64KiB pool, and the 512KiB pool are within 10% of the subsection
above (2026-10-29), except, on the 512KiB pool, vLLM library read +12%, vLLM
deletion +10%, and vLLM download -14%. Values are the median of 5 rounds; in the
column names, KiB is the data block and read_ahead is the dm device value.

| Metric | overlayfs | 64KiB | 128KiB, read_ahead 128KiB | 128KiB, read_ahead 1,024KiB | 128KiB, read_ahead 8,192KiB | 256KiB, read_ahead 128KiB | 256KiB, read_ahead 1,024KiB | 256KiB, read_ahead 8,192KiB | 512KiB | 1,024KiB, read_ahead 1,024KiB | 1,024KiB, read_ahead 8,192KiB |
|---|---|---|---|---|---|---|---|---|---|---|---|
| dm device read_ahead (KiB) | (sdd 8,192) | 128 | 128 | 1,024 | 8,192 | 128 | 1,024 | 8,192 | 1,024 | 1,024 | 8,192 |
| Library read CUDA (s) | 1.49 | 3.89 | 3.63 | 1.44 | 1.50 | 3.75 | 1.16 | 1.22 | 1.06 | 1.14 | 0.82 |
| Library read vLLM (s) | 0.81 | 2.17 | 2.06 | 0.82 | 0.86 | 2.20 | 0.66 | 0.68 | 0.62 | 0.64 | 0.44 |
| Library read NeMo (s) | 0.82 | 2.25 | 2.09 | 0.87 | 0.90 | 2.13 | 0.69 | 0.70 | 0.66 | 0.72 | 0.49 |
| Library read requests (CUDA) | 1,451 | 70,584 | 35,776 | 35,414 | 35,359 | 18,400 | 18,060 | 17,998 | 9,538 | 5,206 | 5,141 |
| Per request (KiB) | 3,066 | 63 | 124 | 126 | 126 | 242 | 247 | 247 | 467 | 856 | 867 |
| torch read vLLM (s) | 2.02 | 2.86 | 2.87 | 2.38 | 2.41 | 2.87 | 2.22 | 2.15 | 2.12 | 2.20 | 2.02 |
| import torch vLLM (s) | 2.37 | 3.09 | 3.07 | 2.67 | 2.57 | 3.12 | 2.67 | 2.40 | 2.59 | 2.58 | 2.41 |
| Device reads during import vLLM (GB) | 1.06 | 0.50 | 0.50 | 0.75 | 1.07 | 0.51 | 0.75 | 1.08 | 0.76 | 0.78 | 1.11 |
| Unpack NeMo (s) | 127.4 | 182.6 | 179.1 | 181.8 | 183.0 | 181.0 | 178.9 | 177.0 | 177.1 | 180.8 | 180.3 |
| Disk NeMo (GB) | 46.66 | 49.25 | 49.42 | 49.38 | 49.43 | 49.77 | 49.82 | 49.71 | 50.39 | 51.69 | 51.72 |

- At read_ahead 128KiB, library reads on the 64KiB, 128KiB, and 256KiB pools are
  within 10% of each other (CUDA 3.89, 3.63, 3.75s). The 128KiB pool, however,
  was 7% shorter than the 64KiB pool on CUDA and NeMo with no overlap in ranges
  (vLLM -5%, ranges overlap). Size per request followed block size at 63, 124,
  242KiB, and the request count is inversely proportional to block size.
- Raising read_ahead from 128KiB to 1,024KiB brought the 128KiB pool to
  0.40\~0.42x and the 256KiB pool to 0.30\~0.33x (distinct on all 3 images). At
  read_ahead 1,024KiB, the 256KiB, 512KiB, and 1,024KiB pools were within 10% at
  1.06\~1.16s, and the 128KiB pool was 24\~36% longer at 1.44s (CUDA). The
  1,024KiB pool was 8% longer than the 512KiB pool on CUDA (distinct; vLLM +4%
  and NeMo +9% have overlapping ranges).
- Raising read_ahead from 1,024KiB to 8,192KiB gave +3\~6% on the 128KiB pool
  (distinct on vLLM only), 0\~+5% on the 256KiB pool (ranges overlap), and
  -28\~-32% on the 1,024KiB pool (distinct). The 1,024KiB pool with 8,192KiB was
  the shortest of the 11 conditions at CUDA 0.82s; overlayfs on the same night
  was 1.49s. torch reads, on the other hand, were the same as overlayfs on vLLM
  and 13% longer on NeMo (distinct).
- Within the same pool, changing read_ahead from 128KiB to 8,192KiB reduced the
  request count by only 1.2~2.2%, and the 1,024KiB pool was at 856KiB per
  request even at read_ahead 1,024KiB.
- Device reads during import split by read_ahead: 0.50\~0.51GB at 128KiB,
  0.75\~0.78GB at 1,024KiB, and 1.07\~1.11GB at 8,192KiB. Within the same
  read_ahead, the difference by block size is within 0.03GB on vLLM and 0.06GB
  on NeMo.
- Unpack across the 10 devmapper conditions is within 3.4% on vLLM and NeMo; on
  CUDA it is 26.8\~28.7s, a 7.0% spread (the 64KiB pool at 28.7s is the longest).
  NeMo disk usage followed block size only (3 conditions on the 128KiB pool
  49.38\~49.43GB, 3 conditions on the 256KiB pool 49.71\~49.82GB, the 512KiB pool
  50.39GB, 2 conditions on the 1,024KiB pool 51.69\~51.72GB).

The table below shows 8 Kubernetes pods measured on the same night (3 runs,
2026-10-31). The 128KiB pool with 128KiB and 8,192KiB, and the 256KiB pool with
1,024KiB, are not in this measurement.

| Metric | overlayfs | 64KiB | 256KiB, read_ahead 128KiB | 128KiB, read_ahead 1,024KiB | 512KiB | 1,024KiB, read_ahead 1,024KiB | 256KiB, read_ahead 8,192KiB | 1,024KiB, read_ahead 8,192KiB |
|---|---|---|---|---|---|---|---|---|
| import median (s) | 3.49 (3.00~3.53) | 5.06 (4.98~5.15) | 4.93 (4.59~5.00) | 4.36 (4.35~4.61) | 4.16 (4.14~4.21) | 4.22 (4.03~4.33) | 4.85 (4.84~4.95) | 4.64 (4.49~4.65) |
| import per-pod range (s, 24 pods) | 2.53~3.62 | 4.82~5.39 | 4.48~5.15 | 4.02~4.89 | 3.90~4.37 | 3.80~4.43 | 4.16~5.18 | 3.96~4.76 |
| kubelet availableBytes (GB) | 12.52 | 11.04 | 10.97 | 9.20 | 9.16 | 9.12 | 6.11 | 6.09 |
| Sum of pod working sets (GB) | 3.42 | 5.02 | 5.02 | 6.84 | 6.84 | 6.84 | 9.93 | 9.93 |
| Node Cached (GB) | 1.59 | 3.37 | 3.37 | 5.21 | 5.21 | 5.22 | 8.31 | 8.30 |
| Kernel MemAvailable (GB) | 13.30 | 13.25 | 13.25 | 13.26 | 13.24 | 13.25 | 13.23 | 13.21 |
| Device reads during pod stage (GB) | 1.00 | 2.96 | 3.02 | 4.78 | 4.88 | 5.13 | 7.97 | 8.10 |

- Compared with the 64KiB pool, kubelet available memory was lower by 1.84GB
  (128KiB pool), 1.87GB (512KiB pool), and 1.92GB (1,024KiB pool) for the 3
  conditions at read_ahead 1,024KiB, by 4.93GB and 4.94GB for the 2 conditions
  at 8,192KiB, and by 0.07GB for the 256KiB pool with 128KiB. Pairs with the
  same read_ahead are within 0.08GB regardless of block size. The rise in node
  Cached and in the pod working set sum was the same size in each condition, and
  kernel MemAvailable was 13.21~13.30GB across the 8 conditions.
- Pod import for the 3 conditions at read_ahead 1,024KiB (4.16~4.36s) was
  shorter than the 64KiB pool (5.06s) with no overlap in ranges. On the 1,024KiB
  pool, 8,192KiB (4.64s) was longer than 1,024KiB (4.22s) with no overlap. The
  256KiB pool with 128KiB (4.93s) overlaps with the 64KiB pool.
- Device reads during the pod stage were higher with a larger read_ahead, and
  within the same read_ahead, higher on pools with larger blocks (4.78, 4.88,
  5.13GB at 1,024KiB). The request count varied with block size (64KiB pool
  87,108, 128KiB pool 77,099, 256KiB pool 67,564\~70,005, 512KiB pool 52,729,
  1,024KiB pool 48,376\~49,138).
- Before the pods were created, kubelet availableBytes was 15.96~16.18GB. The
  overlayfs import on this night (3.49s) was 21% longer than on 2026-10-30
  (2.88s), while the 64KiB pool (5.06s vs 5.05s) and the 512KiB pool (4.16s vs
  3.99s) were within 10%. Kubelet available memory for the 3 conditions was
  within 0.04GB of 10-30.

### Writing to a snapshot (overlayfs and devmapper, 2026-10-28)

I mounted an active snapshot of the CUDA image on the node with
`ctr images mount --rw`, then (a) wrote 20,000 4KiB files split across 20
directories and ran sync once, and (b) did 1,000 4KiB overwrites (fixed seed,
fdatasync after each write) on the largest .so in the image
(`libcublasLt.so.13.6.0.2`, 612MB). Device bytes are snapshotter disk values for
the stage, median of 5 rounds. erofs, blockfile, and zfs were not measured on
this night; results measured on 2026-10-31 are in the subsection below.

| Condition | (a) time (s) | (a) device writes (MB) | (a) disk growth (MB) | (b) time (s) | (b) first write (ms) | (b) median of the rest (ms) | (b) device writes (MB) | (b) device reads (MB) | blocks touched x block size (MB) |
|---|---|---|---|---|---|---|---|---|---|
| overlayfs | 0.43 | 93.5 | 82.5 | 0.72 | 313 | 0.270 | 616.7 | 614.0 | (file 612.4) |
| devmapper 64KiB | 0.71 | 104.9 | 100.3 | 1.54 | 7.2 | 1.173 | 110.7 | 63.6 | 62.7 |
| devmapper 128KiB | 0.72 | 105.1 | 101.6 | 1.50 | 6.2 | 1.242 | 165.7 | 120.4 | 119.7 |
| devmapper 256KiB | 0.72 | 105.5 | 105.1 | 1.52 | 5.1 | 1.229 | 254.6 | 217.0 | 216.3 |
| devmapper 512KiB | 0.72 | 106.3 | 110.6 | 1.62 | 5.0 | 1.474 | 381.5 | 350.3 | 349.7 |
| devmapper 1,024KiB | 0.73 | 107.3 | 120.6 | 1.50 | 5.2 | 1.507 | 519.5 | 495.5 | 494.9 |

- overlayfs copies the whole file to the upper layer on the first write (device
  reads 614MB, writes 617MB, disk growth 612MB). That is why the first write
  takes about 1,165x the median of the rest.
- devmapper copies only the blocks touched, so device reads and the growth in
  used pool blocks during the stage match the number of blocks touched. Device
  writes range from 1.76x (64KiB) to 1.05x (1,024KiB) of blocks touched x block
  size, and I did not separate whether that 48~25MB difference is the ext4
  journal or thin-pool metadata.
- Total time for the 1,000 writes was 53% shorter on overlayfs than on the 64KiB
  pool, and not distinct among the devmapper conditions. The median of the
  remaining writes is 0.27ms on overlayfs vs 1.17~1.51ms on devmapper.
- For the 20,000 4KiB files, overlayfs took 39% less time with 11% fewer device
  writes. Among the devmapper conditions, time and device writes were not
  distinct; only disk growth rose with block size, from 100MB to 121MB.
- Even after `ctr images unmount --rm`, disk usage did not return to its
  pre-write level, and on devmapper 1 active snapshot remained in 28 of 30
  cells. Deleting the image brought remaining snapshots to 0 in every cell. I
  did not determine why it remained after unmount.

#### erofs, blockfile, zfs, sequential writes, and overwrites inside a container (2026-10-31)

I added (c) a 1GiB sequential write (copying a random-data file from the root
disk with `dd bs=1M`, then sync) and (d) overwrites inside a container (in a
`ctr run` container, 1 `ctr task exec` running
`dd bs=4096 conv=notrunc,fdatasync` on the same 1,000 pages as (b)) to the same
cell, and measured 6 conditions on the same night (6 conditions x 5 runs,
rotated by 1 position). Device bytes are snapshotter disk (sdd) values for the
stage, and disk growth is the usage difference before and after each step. (d)
runs the dd process 1,000 times, so its time is not compared with (b). (a) and
(b) for overlayfs, the 64KiB pool, and the 512KiB pool are within 10% of the
table above (2026-10-28), except the first overwrite on the 64KiB pool (-13%).
Values are the median of 5 runs.

| Metric | overlayfs | devmapper 64KiB | devmapper 512KiB | erofs | blockfile | zfs |
|---|---|---|---|---|---|---|
| Active snapshot mount | overlay | ext4 (dm thin) | ext4 (dm thin) | overlay | ext4 (loop) | zfs |
| (a) 20,000 4KiB files time (s) | 0.42 | 0.70 | 0.71 | 0.43 | 0.34 | 0.32 |
| (a) device writes (MB) | 93.5 | 104.8 | 106.3 | 93.5 | 89.8 | 1.3 |
| (a) disk growth (MB) | 82.5 | 100.1 | 110.6 | 82.5 | 73.5 | 1.1 |
| (b) first overwrite (ms) | 300 | 6.2 | 5.0 | 328 | 6.7 | 1.1 |
| (b) median of the rest (ms) | 0.255 | 1.174 | 1.522 | 0.243 | 0.841 | 0.617 |
| (b) device writes (MB) | 616.7 | 110.6 | 382.2 | 616.7 | 41.4 | 104.9 |
| (b) device reads (MB) | 613.9 | 63.6 | 350.3 | 623.2 | 1.0 | 96.5 |
| (b) disk growth (MB) | 612.4 | 62.7 | 349.7 | 612.4 | 119.6 | 96.5 |
| (c) 1GiB sequential write time (s) | 0.33 | 0.59 | 0.34 | 0.30 | 1.01 | 0.87 |
| (c) device writes (GB) | 1.074 | 1.075 | 1.075 | 1.074 | 1.074 | 1.689 |
| (c) device reads (MB) | 0.00 | 0.38 | 0.55 | 0.00 | 0.01 | 0.00 |
| (c) disk growth (GB) | 1.074 | 1.074 | 1.074 | 1.074 | 1.074 | 1.075 |
| (d) first overwrite inside the container (ms) | 283 | 5.5 | 5.9 | 291 | 6.2 | 3.7 |
| (d) device writes (MB) | 616.7 | 111.0 | 382.1 | 616.7 | 44.6 | 8.2 |
| (d) device reads (MB) | 612.8 | 64.1 | 350.7 | 626.6 | 1.7 | 97.1 |
| (d) disk growth while the container is alive (MB) | 612.4 | 62.8 | 349.7 | 612.4 | 119.8 | 0.0 |
| (e) snapshots remaining after unmount (5 runs) | 0 | 1 | 1 | 1 | 1 | 1 |

- The erofs active snapshot is an overlay mount (an ext4 upper directory over
  erofs lower layers), so (a) and (b) were not distinct from overlayfs (first
  overwrite 328ms vs 300ms, device reads 623MB vs 614MB, writes the same at
  617MB).
- On blockfile, (a) took 18% less time than overlayfs (distinct) with 4% fewer
  device writes. In (b), device writes were 41MB and reads 1.0MB, yet the disk
  grew by 119.6MB. On zfs, device writes during (a) and (d) were 1.3MB and
  8.2MB, with disk growth of 1.1MB and 0.0MB. zfs device writes in (c) were
  1.69GB, 1.57x the 1GiB.
- For the (c) 1GiB sequential write, the 5 conditions other than zfs show device
  writes of 1.074\~1.075GB and disk growth of 1.074GB, in 0.30\~1.01s. On
  devmapper, the growth in used pool blocks was 1.000\~1.001x of 1GiB / block
  size.
- Device writes for the (d) overwrites inside a container, compared with (b) in
  the same condition, were within 1% on overlayfs, the devmapper family, and
  erofs, 8% higher on blockfile, and 0.08x on zfs (8.2MB vs 104.9MB). Device
  reads were 1.78x on blockfile (1.7MB vs 1.0MB) and within 1% elsewhere. Disk
  growth differed only on zfs (0.0MB vs 96.5MB). After killing and deleting the
  container, 0 snapshots remained in all 30 cells.
- After `ctr images unmount --rm`, 1 active snapshot remained in all 5 runs on
  the 64KiB pool, the 512KiB pool, erofs, blockfile, and zfs, and 0 on
  overlayfs. Standard error was empty, and deleting the image brought all 30
  cells to 0.

### Page cache sharing

Container A, started from the image, reads 1.10GB of CUDA `.so` files, and while
A is still running, container B from the same image reads the same files. Table
values are the node Cached increase per read divided by the amount read,
measured 3 times in the 2026-10-22 2nd-pass filter.

| Condition | First container increase / amount read | Second container increase / amount read |
|---|---|---|
| overlayfs | 1.007 | 0.001 |
| erofs | 2.036~2.046 | 1.006~1.007 |
| devmapper | 1.007 | 1.005~1.009 |
| blockfile | 2.108~2.117 | 2.127~2.130 |
| zfs | 0.813~0.816 | 0.005 |
| zfs-arc4g | 0.813~0.817 | 0.005 |
| overlayfs-xfs | 1.007 | 0.001 |
| overlayfs-btrfs | 1.010 | 0.001 |
| devmapper-xfs | 1.004 | 1.005 |

- All 3 runs fell into the same class (shared below 0.1, 1x at 0.8\~1.3, 2x at
  1.7\~2.6). The change during 10 seconds without reads was 0.4% of the amount
  read or less, and reclaim and swap were 0.
- The zfs first-container value is the node Cached increase plus the ARC data
  increase. It is below 1 because the ARC keeps blocks compressed.
- erofs is 2x on the first container because both the layer blob file cache and
  the erofs file cache get filled. The second container does not read from the
  device again and fills only a new erofs file cache (confirmed 2026-10-13).
- On blockfile, direct I/O on the loop device was off.
- On GCP amd64 on 2026-10-24 (kernel 7.0.0-1014-gcp, pd-ssd, 3 runs), the 4
  conditions also fell into the same classes. For the second container:
  overlayfs 0.000, erofs 1.004, devmapper 1.003\~1.005, blockfile 2.017\~2.018.

#### Page cache sharing with Apptainer (appendix, 2026-10-24)

Apptainer, a container tool used in HPC (High Performance Computing), keeps an
image in 1 SIF (Singularity Image Format) file and mounts the SquashFS inside it
to run a container. It is not a containerd snapshotter, but I used the same
method to check whether 2 containers from the same image share the page cache.
The check ran on the GCP VM above with Apptainer 1.5.4 and 1 SIF (4.64GB) built
from the CUDA image. In each of the 3 modes in the table, I read 1.14GB of `.so`
files 3 times.

| Mode | Settings | First container increase / amount read | Second container increase / amount read | First and second read (s) |
|---|---|---|---|---|
| setuid, shared loop device | `allow setuid-mount squashfs = yes`, `shared loop devices = yes` | 1.715 | 0.001 | 6.08\~6.25, 0.62\~0.63 |
| setuid, separate loop devices | `allow setuid-mount squashfs = yes`, `shared loop devices = no` | 1.715~1.716 | 1.007~1.008 | 6.14\~6.18, 5.29\~5.41 |
| User namespace (`--userns`, squashfuse) | Both at their defaults (`iflimited`, `no`) | 1.712~1.713 | 1.004~1.005 | 3.51~3.56, 2.81 |

- The second container shared the cache only in the mode with both settings set
  to `yes`. In the other 2 modes the second container used additional cache equal
  to the amount read, which puts them in the same class as erofs and devmapper.
- With only `shared loop devices` set to `yes`, the second container did not share
  the cache and used additional cache equal to 1.040x the amount read (1 rehearsal
  run with a small image, 52MB read). The reason is the default of
  `allow setuid-mount squashfs` (`iflimited`): unless a `limit container` setting
  or the ECL (Execution Control List) is in use, it is treated as `no`, so setuid
  mode also mounts through squashfuse and uses no loop device.
- However, `allow setuid-mount squashfs = yes`, which sharing requires, affects
  security. The Apptainer configuration file warns that setting it to `yes` while
  users have write access to the SIF file enables potential attacks on the
  kernel, and it advises leaving the default.
- The first container's 1.71\~1.72x increase appears to be the compressed SIF
  blocks (0.81GB read from the device, 0.71x the amount read) plus the
  decompressed pages (1x), both kept in the cache. In the 2 modes that do not
  share, the second container read nothing from the device and filled only new
  decompressed pages, so its increase was about 1x.
- This checked the page cache only. I did not compare start time or image build
  time with containerd. The result comes from 1 SIF on 1 VM, and I did not look
  into why the first read is shorter with squashfuse than in setuid mode.

### Kubernetes path

The table below shows values read from the kubelet summary API
(`/stats/summary`) and the worker's `/proc/meminfo` after creating 8 pods from
the same vLLM image at once and letting all of them finish `import torch`. The
pods have no memory limits; values are the median of 3 runs (minimum\~maximum),
measured on 2026-10-24. I repeated the same measurement 5 times on 2026-12-05;
kubelet availableBytes and the sum of pod working sets were within 0.1GB of
this table (import medians were 0.10\~0.74s shorter).

| Metric | overlayfs | erofs | devmapper | blockfile | zfs | zfs-arc4g |
|---|---|---|---|---|---|---|
| import median (s) | 2.71 (2.68~2.74) | 2.72 (2.70~2.79) | 4.80 (4.74~4.90) | 5.16 (4.90~5.19) | 3.18 (3.08~3.19) | 3.29 (3.24~3.52) |
| import per-pod range (s, 24 pods) | 2.27~2.98 | 2.16~2.97 | 4.51~5.14 | 4.44~5.41 | 2.69~3.48 | 2.81~3.79 |
| kubelet availableBytes (GB) | 12.53 (12.52~12.54) | 10.37 (10.30~10.37) | 11.02 (11.01~11.04) | 8.22 (8.22~8.24) | 12.17 (12.15~12.17) | 12.17 (12.13~12.18) |
| Sum of pod working sets (GB) | 3.42 (3.41~3.43) | 5.69 (5.66~5.69) | 5.01 (5.01~5.02) | 7.97 (7.97~7.98) | 3.83 | 3.83 |
| Node Cached (GB) | 1.58 (1.57~1.60) | 4.10 (4.09~4.12) | 3.38 (3.36~3.39) | 12.82 (12.76~13.05) | 1.78 (1.75~1.79) | 1.76 (1.75~1.77) |
| Kernel MemAvailable (GB) | 13.00 (12.99~13.34) | 13.03 (12.99~13.31) | 12.99 (12.98~13.25) | 13.02 (13.01~13.29) | 11.80 (11.73~11.96) | 11.96 (11.94~11.97) |
| imageFs usedBytes (GB) | 25.7 | 25.7 | 33.0 (33.0~33.3) | 343.6 | 14.6 | 14.6 |
| imageFs capacityBytes (GB) | 126.2 | 126.2 | 157.4 | 128.8 | 123.8 | 123.8 |

- Before the pods were created, kubelet availableBytes was 15.99~16.19GB in
  every condition, so the differences arose while the 8 pods were importing.
- The order of node Cached matches the classes in the page cache sharing
  section.
- devmapper's imageFs capacityBytes (157.4GB) matches the capacity of the
  working disk holding the containerd root, not the snapshotter disk.

devmapper data block size was measured separately on 2026-10-27 (same method, 3
runs). overlayfs import in this table is 15% longer than in the table above, so
I did not merge the 2 tables.

| Metric | overlayfs | devmapper (64KiB) | devmapper-bs512 | zfs |
|---|---|---|---|---|
| import median (s) | 3.12 (2.87~3.21) | 4.71 (4.63~4.88) | 3.92 (3.84~3.96) | 3.30 (3.19~3.42) |
| import per-pod range (s, 24 pods) | 2.46~3.33 | 4.53~5.17 | 3.61~4.20 | 2.84~3.67 |
| kubelet availableBytes (GB) | 12.55 (12.53~12.55) | 11.04 (11.03~11.04) | 9.17 (9.16~9.21) | 12.19 (12.17~12.24) |
| Sum of pod working sets (GB) | 3.41 (3.40~3.42) | 5.01 (5.01~5.02) | 6.84 (6.84~6.85) | 3.84 (3.83~3.84) |
| Node Cached (GB) | 1.56 (1.55~1.58) | 3.36 (3.36~3.37) | 5.20 (5.19~5.20) | 1.75 |
| Kernel MemAvailable (GB) | 13.04 (13.04~13.30) | 13.04 (13.00~13.27) | 13.03 (13.00~13.30) | 11.97 (11.81~11.99) |
| Device reads during pod stage (GB) | 0.97~0.99 | 2.91~2.95 | 4.73~4.90 | 0.21 |

- On zfs, the ARC was 1.0GB after the 8 pods, and MemAvailable was 1.04~1.07GB
  lower than in the other conditions, a difference almost equal to the ARC size.
  Kubelet available memory being 0.36GB lower than overlayfs is close to the
  difference in the pod working set sum (+0.43GB). The ARC did not reach the
  4GiB cap, so the memory metrics of zfs-arc4g were the same as zfs, and I left
  it out of the table.
- In kubelet 1.37, image GC (`pkg/kubelet/images/image_gc_manager.go`) and the
  eviction signal `imagefs.available` (`pkg/kubelet/eviction/helpers.go`) use
  imageFs capacityBytes and availableBytes. These 2 files contain no code that
  reads usedBytes.

### Snapshotters dropped in screening

These are the results of the 2026-10-20 1st-pass screening (7 candidates, 1 run
each), the 10-21 btrfs diagnosis, and the 10-22 2nd-pass filter (native-xfs).

| Snapshotter | Result |
|---|---|
| btrfs | The first NeMo pull was cancelled by the CRI progress timeout (bytes received did not grow for 5 minutes), and the follow-up pull was cut off at the 90-minute cell limit. Diagnosis (2026-10-21) showed that most of the unpack time went to the usage calculation run on every layer commit (`fs.DiffUsage`), and on btrfs this comparison reads file contents. It reached 98 of the 100 layers by the 102.5-minute diagnostic limit |
| native | It copies the whole parent snapshot for every layer, so on ext4 the disk filled up on NeMo. On xfs (reflink) the disk did not fill, but time grew with each layer and it reached 59 layers by the cell limit (5,400 seconds). On the same xfs, vLLM took 2,161s to unpack and 111.4s to start a container |

During screening, the CRI progress timeout fired when CRI still counted requests
as in progress after the download finished (a request count leak) and unpack
went past 5 minutes. On the same night, 6 of the 7 first NeMo pulls left
requests behind; the other snapshotters were not cancelled because their
remaining unpack took less than 5 minutes.

### erofs settings (phase 1, on the ext4 working disk)

This is the phase 1 measurement from 2026-10-07~15 that compared only overlayfs
and erofs. It ran on the containerd working disk (ext4), not a snapshotter disk,
so I did not merge it with the tables above. The baseline is given on each row,
and runs are 5 unless noted otherwise.

| Setting | Baseline | Effect | Cost |
|---|---|---|---|
| Pre-converted cache (`layer_content_caches`) | Conversion on the node | pull 0.1~0.44s (3s over a real network on GCP, see "Pulls over a real network" below). The node does no download or conversion | Building the cache takes 5~9x the unpack time (CUDA 193s, vLLM 598s, NeMo 975s, 2 runs), cache disk 80GB. Image disk accounting in the "Failures and measured risks" section |
| Compressed cache (lz4hc, zstd) | Uncompressed cache | Cache disk from 80GB to 41GB (lz4hc) | Large-file reads +16\~38%, small-file reads up to +51%, build +4\~11% (1 run). NeMo container creation fails |
| Compressed blobs (compressed on the node) | No compression | Disk -34~46% | pull +12\~23%, containerd CPU 2.2\~2.8x, large-file reads lz4hc +17\~46%, zstd +59\~86%. NeMo container creation fails |
| `set_immutable` | Off | Prevents blobs from being deleted or modified | Unpack +2~10% (10 runs). Cannot be used with the pre-converted cache |
| fs-verity | No integrity | Verifies blobs when they are read | pull +3\~4% (CUDA, vLLM; NeMo excluded because its baseline range was wide), small-file reads +15%, large-file reads +11\~23%. Cannot be used with the pre-converted cache |
| dm-verity | No integrity | Verifies per block. The path that combines it with the pre-converted cache (`--dmverity` when building the cache) was not measured | pull +3~4% (same range as fs-verity), container start that grows in proportion to the layer count (NeMo +3.4s), small-file reads 2.5x |
| tar index (`enable_tar_index`) | Native conversion | Nothing improved on the measured metrics | Longer unpack than native on all 3 large images (+15~64% vs overlayfs) |

The following were confirmed with configurations outside the official releases
(a containerd patch for measurement, a kernel build).

| Configuration | Result |
|---|---|
| Page cache sharing (`inode_share`, kernel `CONFIG_EROFS_FS_PAGE_CACHE_SHARE`) | The erofs file cache did not grow as containers were added (+0.004GB). The 2x on the first container (blob file cache plus erofs file cache) remains, however. The Ubuntu kernel has this option off, and containerd 2.4.1 cannot change erofs mount options |
| Merged metadata (`fsmeta.erofs`) | erofs mounts per container dropped from 37 (vLLM) to 1. Reads and start were the same, however (1 run), and the page cache for 8 pods did not shrink (3 runs). containerd 2.4.1 only reads it and has no feature to build it, so I built it with an experimental feature of mkfs.erofs 1.9.4 |
| directio mount | The blob file cache disappeared (from 1.28GB to 0). In exchange, small-file reads took 4.3x and large-file reads 2.4x as long, and import torch was +13~15% (vLLM 3 runs, NeMo 2 runs) |

Parallel unpack (`max_concurrent_unpacks`) is a setting shared by overlayfs and
erofs; table values are unpack time (s).

| Image / snapshotter | 1 (20 runs) | 2 (5 runs) | 4 (10 runs) | 8 (5 runs) |
|---|---|---|---|---|
| CUDA overlayfs | 22.1 | 14.0 | 11.8 | 12.6 |
| CUDA erofs | 21.1 | 13.0 | 11.6 | 11.2 |
| vLLM overlayfs | 77.6 | 56.9 | 52.7 | 54.3 |
| vLLM erofs | 107.7 | 92.0 | 89.0 | 88.8 |
| NeMo overlayfs | 124.7 | 70.7 | 52.2 | 51.6 |
| NeMo erofs | 111.5 | 62.4 | 45.1 | 42.4 |

Most saturated at 4 (8 vCPU node), and erofs on vLLM dropped the least, at -17%.

#### Pulls over a real network (GCP amd64, 2026-10-13)

The measurements above pull images from a registry on the same host, so I also
pulled the amd64 images on a GCP VM directly from the public registries (Docker
Hub, nvcr.io). Pull is the `crictl pull` time, download and unpack together, and
the amount received is 10.6GB for vLLM and 19.5GB for NeMo. Values are medians of
3 runs in seconds, with the range for the pull.

| Image | Item | overlayfs | erofs | erofs with the pre-converted cache |
|---|---|---|---|---|
| vLLM | Pull | 239.9 (237.4~241.9) | 269.0 (267.6~272.6) | 3.3 (3.1~3.3) |
| vLLM | Container start | 4.23 | 3.57 | 1.54 |
| vLLM | Large-file read (CUDA libraries) | 10.10 | 10.21 | 10.74 |
| vLLM | Small-file read (torch directory) | 9.78 | 6.67 | 7.86 |
| vLLM | import torch | 8.98 | 9.02 | 9.00 |
| vLLM | Image deletion | 7.04 | 0.36 | 0.26 |
| NeMo | Pull | 450.2 (443.6~450.4) | 383.8 (380.3~384.2) | 3.1 (3.0~3.1) |
| NeMo | Container start | 5.76 | 3.92 | 1.70 |
| NeMo | Large-file read (CUDA libraries) | 8.32 | 8.33 | 8.52 |
| NeMo | Small-file read (torch directory) | 8.71 | 4.95 | 4.95 |
| NeMo | import torch | 7.56 | 7.15 | 6.65 |
| NeMo | Image deletion | 24.23 | 0.47 | 0.36 |

- The erofs pull took 12% longer than overlayfs for vLLM and 15% less for NeMo,
  the same direction as the unpack measured on the M4.
- With the pre-converted cache the node receives only the manifest and config
  (0.15MB or less), so a pull took about 3 seconds. However, the cache was on a
  disk attached to the VM, and I did not measure storage shared by several nodes.
- Building the cache took 1,158 seconds for vLLM (cache size 25.1GB) and 2,071
  seconds for NeMo (46.8GB) in 1 run, about 2x the M4 (598 and 975 seconds).
- I did not record whether this VM had igzip or unpigz (the setup script installs
  neither).
- These are 3 runs on 1 VM. The read and deletion values include the effect of
  the network disk's (pd-balanced) throughput cap, so I did not compare those
  values with the other tables.

## Reading the numbers

- "Distinct" means the round value ranges of 2 conditions do not overlap and the
  median difference is at least 5% for time, 0.1GiB for memory, and 1% for disk.
  It is a descriptive criterion set during analysis after measurement, not a
  statistical test. I did not use it for the Kubernetes tables, which have only
  3 runs, and applied 5% the same way to device write bytes in the write cost
  tables.
- Memory consumption and kernel MemAvailable count reclaimable cache as
  available memory. kubelet availableBytes, on the other hand, counts part of
  the page cache as working set. That is why the gap between MemAvailable and
  kubelet availableBytes differs by condition.
- devmapper's 64KiB data block comes from the development example, one of the 2
  thin-pool examples in the containerd docs. The docs say that this example,
  which uses loopback devices, is slow and not recommended for production, and
  the output of the production example (direct-lvm) shows a 512KiB data block. I
  kept the 64KiB data block from the development example but built the pool on a
  block device as the base configuration, and treated 128~1,024KiB as
  configuration variants. For values closer to a production setup, read the
  devmapper-bs512 results, which use the same data block size as the production
  example.
- Compared with the same 5 conditions and zfs-arc4g measured on a different
  night (2026-10-23), medians for vLLM unpack, disk, start, reads, and deletion
  are mostly within 10%. The ones beyond 10% are blockfile's NeMo torch read
  (-16%) and vLLM deletion (-22%). That night's overlayfs and zfs-arc4g have 4
  runs, because a disk preparation defect in the harness lost cells. NeMo unpack
  in the results table is also within 3% of the phase 1 NeMo unpack (overlayfs
  124.7s, erofs 111.5s). Re-measuring the same 3 conditions (overlayfs,
  devmapper, devmapper-bs512) on 2026-10-28 also gave values within 10% of the results tables (except
  bs512 NeMo library read, -17%), and kubelet available memory for the 3
  Kubernetes conditions was within 0.01GB. Re-measuring the same 3 conditions
  and devmapper-bs512-ra128 on 2026-10-29\~30 also gave values within 10% of
  10-28 (except bs512 vLLM deletion, -13%). In that run, kubelet available
  memory for the 3 Kubernetes conditions was within 0.03GB, and pod import on
  the 64KiB pool was 7\~9% longer. Re-measuring the same 3 conditions on
  2026-10-30\~31 also gave values within 10% of 10-29 (except bs512 vLLM library
  read +12%, vLLM deletion +10%, vLLM download -14%). In that run, kubelet
  available memory for the 3 Kubernetes conditions was within 0.04GB, and
  overlayfs pod import was 21% longer. (a) and (b) for the 3 write cost
  conditions are within 10% of 10-28 (except the first overwrite on the 64KiB
  pool, -13%).

## Limits

- "Distinct" is a descriptive criterion set during analysis after measurement,
  not a statistical test ("Reading the numbers" section).
- The node is 1 VirtualBox VM running on the M4, and the snapshotter disk is a
  VDI on the host SSD. Device latency and costs that depend on request size may
  therefore differ from a real server. On GCP pd-ssd, devmapper's first read was
  similar to the other conditions (3.82\~3.83s vs 3.81\~4.18s; not compared
  directly with the M4 because the amount read and the disk differ).
- The registry is a VM on the same host, so download times differ from pulling
  over a real network.
- There is no real GPU or inference, and reads were measured only up to import
  torch.
- The Kubernetes path table, the page cache measurements, the pulls over a real
  network, and the Apptainer measurements have 3 runs (the GCP cache build and
  the Apptainer rehearsal have 1). The
  Kubernetes path was measured 5 more times on 2026-12-05, and the eviction
  demonstration has 1 run on 2026-10-15 and 5 runs on 12-05.
- In the data block conditions, dm read_ahead changes along with the block. The
  overnight conditions (5 rounds) that separate the two are read_ahead 128KiB on
  the 512KiB pool (2026-10-28, 10-29); 1,024KiB and 8,192KiB on the 64KiB pool,
  8,192KiB on the 512KiB pool, and 128KiB on the 1,024KiB pool (10-29); and 128,
  1,024, 8,192KiB on the 128KiB and 256KiB pools plus 1,024, 8,192KiB on the
  1,024KiB pool (10-30). There is no 2,048KiB on the 64KiB pool, and the
  defaults for the 128KiB and 256KiB pools (256, 512KiB) exist only on
  2026-10-28. The Kubernetes measurements lack 128KiB and 8,192KiB on the 128KiB
  pool and 1,024KiB on the 256KiB pool, and read_ahead 128KiB on the 512KiB pool
  exists only on 2026-10-29. Absolute values of per-request latency and
  concurrency were measured on a VDI and may differ from a real server.
- Not measured: the CoW (Copy-on-Write) unit of blockfile and zfs (only device
  bytes recorded), zfs compression settings for writes and `compression=off`,
  devmapper pool metadata usage, ARC reclaim under pressure, and the layer count
  at which compressed erofs fails to create containers. Write cost device bytes
  count only what reached the device within the cell stage, so some stage values
  come out small, as with zfs (a) and (d).
- Causes not determined: the 2 values of blockfile torch reads (traced as far as
  the difference in sdd request size); why overlayfs-xfs torch reads are shorter
  than overlayfs despite the same request pattern; why read time on the 64KiB
  pool varies with read_ahead while the request count (about 70,000) and size
  per request (63KiB) stay the same (per-request latency and average concurrency
  computed from the measurement cells' diskstats grow with read_ahead: the
  128KiB pool on 2026-10-30 shows 0.36, 0.66, 5.21ms and 3.5, 16, 124 requests
  at read_ahead 128, 1,024, 8,192KiB); and why read_ahead 8,192KiB on the 64KiB
  pool has longer library reads (+10%) and pod import (6.78s vs 5.04s) than
  1,024KiB.
- In a block layer trace (2026-10-31, CUDA, 3 runs, time values not used), the
  512KiB pool with read_ahead 128KiB and the 256KiB pool (read_ahead 512KiB) had
  the same sdd request count (17,736\~17,893 vs 17,790\~17,889) and request size
  (97% in the 256KiB bucket), while the number of requests in flight at once was
  1.5\~1.6 vs 4.9\~5.1. The bios arriving at the snap device were 256KiB vs
  1,024KiB. Reading the same file with `dd bs=1M` changes the request count on
  the 512KiB pool from 17,700 to 9,020\~9,069 (490\~493KiB per request), so size
  per request follows the smaller of the read call size (cat 9.4, snap device
  bio 256KiB) and the data block.
- Total 257\~1,024-byte kmalloc allocations during NeMo unpack (2026-10-31, 2
  runs, frees not subtracted) were 1,682\~1,685MiB on overlayfs-xfs and 103MiB on
  overlayfs, and 99.9% of the overlayfs-xfs amount was allocated in
  `xlog_cil_alloc_shadow_bufs [xfs]`. Net growth of the kmalloc 1KiB and 512B
  caches over the same stage was 332\~338MiB vs 38MiB.
- Results are for containerd 2.4.1, erofs-utils 1.9.4, kernel 7.0, and kubelet
  1.37.0.

## Reproducing

| What | Files |
|---|---|
| VM definition | `vm/Vagrantfile`, `vm/scratch_format.sh` |
| Kubernetes cluster | `k8s/` |
| Snapshotter config and disk preparation | `harness/snap2-mode.sh`, `harness/snap2-disk.sh` (for Kubernetes, `harness/snap2-mode-k.sh`, `harness/snap2-disk-k.sh`) |
| Cells | `harness/snap2-pullcell4.sh` (main rounds), `harness/snap2-writecell.sh` (write cost), `harness/snap2-writecell2.sh` (extended write cost), `harness/snap2-tracecell.sh` (block layer trace), `harness/snap2-slabcell.sh` (kmalloc allocation site), `harness/snap2-pccheck.sh` (page cache sharing) |
| Runners | `harness/run_focus4.sh` (main rounds, fixed read_ahead conditions), `harness/run_cell7.sh` (1 trace, kmalloc, or extended write cell), `harness/run_focus5.sh` (data block size and write cost), `harness/run_filter2.sh` (2nd-pass filter, page cache sharing), `harness/run_screen.sh` (1st-pass screening) |
| Kubernetes runners | `harness/run_k8s4.sh` (6 conditions), `harness/run_k8s5.sh` (data block 512KiB), `harness/run_k8s6.sh` (data block size and read_ahead, including the 7th-pass grid) |
| Analysis tables | `harness/readout_focus3.py`, `harness/readout_k8s.py` |
| Phase 1 | `harness/run_window.sh` (parallel unpack and `set_immutable`), `harness/run_cache.sh` (pre-converted cache, fs-verity, dm-verity), `harness/erofs-cell.sh`, `harness/erofs-pullcell.sh`, `harness/cache-build.sh` (cells) |
| zstd layers and parallel unpack | `harness/run_wide.sh` (runner), `harness/snap4-mode.sh`, `harness/snap4-pullcell.sh` (cells), `harness/zstd_convert.py`, `harness/flat_zst.sh` (image conversion), `harness/readout_wide.py` (analysis table) |
| Memory limits and eviction demonstration | `harness/run_memimpact.sh` (memory limits 3 runs, eviction 1 run), `harness/run_evict5.sh` (eviction 5 runs) |
| btrfs diagnosis | `harness/btrfs-diag.sh` |
| GCP | `gcp/run_gcp_snapbench.sh`, `gcp/vm_pc.sh` (page cache), `gcp/apptainer-pc.sh` (Apptainer), `gcp/run_gcp.sh` (pulls over a real network) |
| Preliminary measurement of the next version | `harness/run_ctrdmain.sh` (runner), `harness/snap3-mode.sh`, `harness/snap3-pullcell.sh` (cells), `harness/readout_ctrdmain.py` (analysis table), `harness/go-erofs-dirscale/` (standalone converter test) |
