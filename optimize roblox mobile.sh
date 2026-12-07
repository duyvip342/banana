#!/usr/bin/env bash
# ============================================================================
#  TOI_UU_LAG.sh  -  bộ giảm lag Roblox trên Android, chạy trong Termux
#  File đơn, không cần cài thêm gì. Có root thì ăn nhiều hơn.
# ----------------------------------------------------------------------------
#  CÁCH DÙNG
#    bash TOI_UU_LAG.sh apply      # áp FFlag + chỉnh kernel (root) + cài Luau
#    bash TOI_UU_LAG.sh status     # xem RAM / swap từng tab đang chạy
#    bash TOI_UU_LAG.sh launch            # mở Roblox (place mặc định)
#    bash TOI_UU_LAG.sh launch <pkg> <link private>
#    bash TOI_UU_LAG.sh restore    # trả lại mọi thứ như trước (rất nên thử 1 lần)
#    bash TOI_UU_LAG.sh lua         # chỉ giải nén phần Luau in-game ra /sdcard
#
#  NÓ LÀM GÌ (3 tầng, xếp theo mức ăn)
#    1. FFlag  -> ghi ClientAppSettings.json vào từng package Roblox / Delta.
#                 Đây là phần ăn nhất và không cần root.
#                 (240 cờ lấy từ bộ headless cùng nguồn bạn gửi)
#    2. Kernel -> swapfile, swappiness, KSM, page-cluster... CHỈ khi có root.
#    3. Luau   -> giải nén "Peak Headless v8.3" ra /sdcard để bạn nạp vào
#                 executor (autoexec). Phần này cần executor + Delta/Wave,
#                 script chỉ đặt file đúng chỗ, KHÔNG tự inject được.
#
#  NÓ KHÔNG LÀM GÌ
#    - Không xoá texture/asset của game, không sửa file game.
#    - Không đăng nhập, không lấy cookie, không gửi gì lên mạng.
#    - Không làm game chạy nhanh hơn server; chỉ cắt chi phí vẽ/mô phỏng.
#
#  ĐO TRƯỚC / SAU (đừng tin cảm giác)
#    dumpsys meminfo com.roblox.client | grep -E "TOTAL|TOTAL PSS"
#    top -b -n1 | head -15
#    Làm 1 tầng, đo lại, rồi mới làm tầng sau.
# ============================================================================

set -u

SMB="${SMB:-/sdcard}"
BACKUP_DIR="${HOME:-/data/data/com.termux/files/home}/.opti_backup"
DEFAULT_PLACE_ID="${PLACE_ID:-8737899170}"      # PS99
SWAP_MB="${SWAP_MB:-2048}"
SWAPPINESS="${SWAPPINESS:-60}"

C_R=$'\033[31m'; C_G=$'\033[32m'; C_Y=$'\033[33m'; C_B=$'\033[36m'; C_0=$'\033[0m'
say()  { printf '%s\n' "$*"; }
ok()   { printf '%s%s%s\n' "$C_G" "$*" "$C_0"; }
warn() { printf '%s%s%s\n' "$C_Y" "$*" "$C_0"; }
err()  { printf '%s%s%s\n' "$C_R" "$*" "$C_0"; }

# ---------------------------------------------------------------- tiện ích ---
have_root() {
  command -v su >/dev/null 2>&1 || return 1
  su -c 'id' 2>/dev/null | grep -q 'uid=0'
}

as_root() { su -c "$1" 2>/dev/null; }

roblox_pkgs() {
  local p
  p="$(pm list packages 2>/dev/null | sed 's/^package://' | grep -i 'roblox' | sort -u)"
  if [ -z "$p" ]; then
    p="$(pm list packages 2>/dev/null | sed 's/^package://' | grep -iE 'com\.roblox|com\.rbx' | sort -u)"
  fi
  printf '%s\n' "$p" | sed '/^$/d'
}

pkg_pid() { pidof "$1" 2>/dev/null | awk '{print $1}'; }

# ------------------------------------------------------------------ FFlag ---
write_fflags() {
  local pkg="$1" dir i=0 total=0
  local json="$2"
  for dir in \
      "$SMB/Android/data/$pkg/files/ClientSettings" \
      "$SMB/Android/data/$pkg/files/Delta/ClientSettings" \
      "$SMB/Android/data/$pkg/files/gloop/external/ClientSettings"
  do
    if mkdir -p "$dir" 2>/dev/null; then
      if printf '%s\n' "$json" > "$dir/ClientAppSettings.json" 2>/dev/null; then
        i=$((i+1)); total=$((total+1))
      fi
    fi
  done
  # đường dẫn riêng (cần root) - Flutter/Delta đọc bản trong data
  if have_root; then
    local uid tmpf d
    uid="$(as_root "stat -c %u:%g /data/data/$pkg" | tr -d '\r')"
    tmpf="/data/local/tmp/oc_ff_$$.json"
    as_root "cat > $tmpf" <<<"$json"
    for d in "/data/data/$pkg/files/ClientSettings" "/data/data/$pkg/files/exe/ClientSettings"; do
      if as_root "mkdir -p '$d' && cp -f '$tmpf' '$d/ClientAppSettings.json' && chown -R $uid '$d' && chmod 660 '$d/ClientAppSettings.json'"; then
        i=$((i+1)); total=$((total+1))
      fi
    done
    as_root "rm -f $tmpf"
  fi
  printf '  %-28s %s\n' "$pkg" "$([ "$i" -gt 0 ] && echo "$i vị trí OK" || echo "KHÔNG ghi được (bị chặn scoped storage)")"
}

do_fflags() {
  local json
  json="$(cat <<'JSON_EOF'
{
  "DFFlagDebugPauseVoxelizer": "True",
  "DFIntTextureCompositorActiveJobs": "1",
  "DFIntPerformanceControlTextureQualityBestUtility": "-1",
  "DFIntCSGLevelOfDetailSwitchingDistance": "0",
  "DFIntCSGLevelOfDetailSwitchingDistanceL12": "0",
  "DFIntCSGLevelOfDetailSwitchingDistanceL23": "0",
  "DFIntCSGLevelOfDetailSwitchingDistanceL34": "0",
  "FFlagDebugSkyGray": "True",
  "DFIntDebugFRMQualityLevelOverride": "1",
  "FIntFRMMinGrassDistance": "0",
  "FIntFRMMaxGrassDistance": "0",
  "FIntTaskSchedulerAutoThreadLimit": "2",
  "FIntTaskSchedulerThreadMin": "1",
  "DFIntDebugDynamicRenderKiloPixels": "16",
  "DFIntTextureCompositorLowResFactor": "4",
  "FFlagTextureCompositorEagerRebake": "False",
  "FIntDebugTextureManagerSkipMips": "8",
  "DFIntDebugLimitMinTextureResolutionWhenSkipMips": "8",
  "FIntTerrainArraySliceSize": "0",
  "DFIntMaxFrameBufferSize": "1",
  "FIntRenderLocalLightUpdatesMax": "0",
  "FIntRenderLocalLightUpdatesMin": "0",
  "DFIntHttpCacheCleanMinFilesRequired": "1",
  "DFIntHttpCacheCleanMaxFilesToKeep": "1",
  "DFIntHttpCacheAsyncWriterMaxPendingSize": "1048576",
  "DFIntHttpCacheCleanScheduleAfterMs": "30000",
  "DFIntHttpCurlMaxCachedHandlesPerHost": "2",
  "DFIntHttpCurlConnectionCacheSize": "4",
  "DFIntBatchThumbnailResultsSizeCap": "1",
  "DFIntContentProviderPreloadHangTelemetryHundredthsPercentage": "0",
  "FIntRenderMaxShadowAtlasUsageBeforeDownscale": "0",
  "FIntDebugForceMSAASamples": "0",
  "FIntGrassMovementReducedMotionFactor": "0",
  "FIntTerrainOTAMaxTextureSize": "4",
  "FIntRenderLocalLightFadeInMs": "0",
  "DFIntAssetPreloading": "0",
  "DFIntNumAssetsMaxToPreload": "0",
  "DFIntMaxMissedWorldStepsRemembered": "1",
  "DFFlagDisableDPIScale": "True",
  "FIntRenderMeshOptimizeVertexBuffer": "1",
  "FFlagVideoCaptureServiceEnabled": "False",
  "FIntGraphicsOptimizationModeFRMFrameRateTarget": "1",
  "FIntGraphicsOptimizationModeMaxFrameTimeTargetMs": "1000",
  "DFIntGraphicsOptimizationModePerformanceScalePercent": "10",
  "FFlagFastGPULightCulling3": "True",
  "FFlagUserSoundsUseRelativeVelocity2": "True",
  "FFlagEnableInGameMenuChrome": "False",
  "FFlagEnableInGameMenuModernization": "False",
  "FFlagEnableBubbleChatFromChatService": "False",
  "DFIntRenderClampRoughnessMax": "0",
  "DFIntClusterCompressionLevel": "0",
  "DFIntClientLightingTechnologyChangedTelemetryHundredthsPercent": "0",
  "DFIntMemoryUtilityCurveTotalMemoryReserve": "1800000000",
  "DFIntInitialAudioAssetCacheSize": "4000000",
  "DFIntPerformanceControlSoundCacheFixedHeadroomMB": "1",
  "DFIntFontSubsystemEvictionThresholdMs": "10000",
  "DFIntWrapContentProviderHotCacheSize": "262144",
  "FIntWrapContentProviderMaxBundleCount": "2",
  "FIntVulkanAllocatorMaxPooledAllocationKB": "32",
  "FIntLuauGcGoal": "105",
  "FIntLuauGcGoalStartup": "140",
  "FIntLuauGcStartupWorkingSetMb": "32",
  "DFIntLuauGcStepMul": "350",
  "DFIntLuauGcStepSizeKb": "16",
  "FIntMeshContentProviderForceCacheSize": "4194304",
  "FIntDefaultMeshCacheSizeMB": "2",
  "FIntSmoothClusterTaskQueueMaxParallelTasks": "1",
  "DFIntNetworkStreamingGCMaxMicroSecondLimit": "8000",
  "DFIntNetworkStreamingGCUrgentMaxMicroSecondLimit": "12000",
  "DFIntStreamJobNOUVolumeCap": "1500",
  "DFIntStreamJobNOUVolumeLengthCap": "64",
  "DFIntMaxClientSimulationRadius": "200",
  "DFIntMaxProcessPacketsStepsPerCyclic": "20",
  "DFIntMaxProcessPacketsStepsAccumulated": "60",
  "DFIntMaxProcessPacketsJobScaling": "20",
  "DFIntClientPacketMaxDelayMs": "30",
  "DFIntRakNetResendRttMultiple": "2",
  "DFIntMaxFramesToSend": "4",
  "DFIntWaitOnRecvFromLoopEndedMS": "1500",
  "DFIntWaitOnUpdateNetworkLoopEndedMS": "1500",
  "DFIntWorldStepMax": "4",
  "DFIntInterpolationNumParallelTasks": "2",
  "FFlagAdServiceEnabled": "False",
  "FFlagEnableExperienceNotificationOptInPrompt": "False",
  "FFlagEnableChromeAudioFocusManagement": "False",
  "DFIntTrackCountryRegionAPIHundredthsPercent": "0",
  "DFIntHttpInfluxHundredthsPercentage": "0",
  "FFlagAnimationClipMemCacheEnabled": "False",
  "FFlagRenderDebugCheckThreading2": "False",
  "FFlagDebugCheckRenderThreading": "False",
  "FFlagEnableInGameMenuDurationLogger": "False",
  "FFlagEnablePreferredTextSizeGuiService": "False",
  "FFlagEnableMaterialGenerator": "False",
  "FFlagEnablePerfAudioCollection": "False",
  "FFlagRenderNoLowFrmBloom": "True",
  "FFlagRenderAllocateShadowMapResourcesOnDemand2": "True",
  "FIntRenderShadowMapDepthCacheMemLimit": "524288",
  "FIntRenderShadowMapDepthCacheMinNodes": "1",
  "FIntGraphicsVulkanARMVaryingBufferMb": "32",
  "FFlagRenderReleaseDeviceCacheOnGarbageCollect": "True",
  "FFlagGpuGeometryManagerSizeBucketing": "True",
  "FFlagVulkanCompressedTextureAliasing": "True",
  "DFIntUITextureHighMaxTotalTextureMemoryMB": "12",
  "DFIntUITextureMediumMaxTotalTextureMemoryMB": "8",
  "DFIntUITextureLowMaxTotalTextureMemoryMB": "4",
  "DFIntUITextureHighMaxSingleTextureMemoryMB": "2",
  "DFIntUITextureHighMaxRenderTextureSize": "512",
  "DFIntUITextureLowMaxRenderTextureSize": "256",
  "DFIntUITextureGCFrameCount": "10",
  "DFIntUIGradientCacheResolution": "64",
  "FFlagCanvasGroupSkipCacheForDefaults": "True",
  "FFlagCanvasGroupSkipCacheOrphansTexture2": "True",
  "DFFlagCanvasGroupIndividualDrawWhenOOM": "True",
  "FIntLuauGcGoalCore": "105",
  "FIntLuauGcGoalNormal": "105",
  "DFIntRenderTextureTargetPercentUsageOfRam": "10",
  "DFIntRenderTextureMipBias": "4",
  "DFIntRenderMeshLodMinBudgetMB": "4",
  "DFIntRenderPostFxBasePixelCount": "65536",
  "DFFlagDebugContentProviderSkipPreloadFromTextureManager": "True",
  "FFlagRenderParticlesCapNonVisibleEmission": "True",
  "FFlagRenderParticlesNonVisibleSimBudget": "True",
  "DFIntRenderParticlesNonVisibleSimBudgetMicros": "50",
  "FIntFMODSoundChannels": "32",
  "DFIntMinAudibleSoundChannels": "1",
  "DFIntMaxAudibleSoundChannels": "4",
  "FIntSoundCacheMinBudgetMB": "1",
  "FIntSoundLowMemoryCacheFloorMB": "1",
  "FIntAudioMetadataCacheSizeKB": "32",
  "DFIntMinSoundStreamSizeBytes": "65536",
  "FIntAnimationClipCacheBytes": "4194304",
  "FIntAnimationClipPlaybackFrozenCacheBytes": "1048576",
  "FIntAnimationClipFullCacheEntries": "16",
  "DFIntAnimationLodCleanupIntervalSeconds": "5",
  "DFIntTerrainGpuMeshMemoryTargetMib": "4",
  "DFIntTerrain_UnpackOnDemand_MinCachedChunks": "8",
  "FIntSmoothTerrainPhysicsCacheSize": "1048576",
  "DFFlagStreamingUnsubscribedTerrainGCEveryStep": "True",
  "FFlagStreamingIntermediateTerrainLODGC": "True",
  "DFIntVoxelGridChunkCacheSoftCap": "64",
  "DFIntVoxelGridChunkCacherHardCap": "128",
  "DFIntComposeDecalCacheMaxSize": "16",
  "DFIntMemCacheMaxCapacityMB": "2",
  "FFlagHttpCacheForcedAssetEviction": "True",
  "FIntPhysicsSolverCollisionPoolBucketSize": "512",
  "FStringGraphicsVulkanVaryingBufferLimitMiB": "0x13B5:.+:.+=16;0x5143:.+:.+=16",
  "FStringGraphicsVulkanVertexOutputsBufferLimitMiB": "0x13B5:.+:.+=16;0x5143:.+:.+=16",
  "FFlagFixTextureCompositorFramebufferManagement2": "True",
  "DFIntMaxCompressedStreamsMemory": "33554432",
  "DFIntNetworkStreamingGCMaxMicroSecondLimitPartsModels": "12000",
  "DFIntNetworkStreamingGCUrgentMaxMicroSecondLimitPartsModels": "20000",
  "DFIntPhysicsStepLimitMaxFPS": "30",
  "DFIntPhysicsStepLimitDutyPercent": "60",
  "DFIntVoxelJobManagerRenderThreadJobTimeMicroSeconds": "500",
  "DFFlagRakNetCapSplitPacketAllocation": "True",
  "DFFlagRakNetLimitReceiveQueue": "True",
  "DFFlagRakNetEnsureAckSendLoopIsFinite": "True",
  "DFFlagRakNetDetectRecvThreadOverload": "True",
  "FIntCoreGlyphAtlasSize": "512",
  "DFIntFontSubsystemEvictionMaxFrameDeltaMs": "1000",
  "DFIntHttpCacheCleanCheckAfterKB": "16384",
  "DFIntHttpCacheEntryUseMmapSizeThresholdBytes": "262144",
  "FIntTaskSchedulerMaxTempArenaSizeBytes": "131072",
  "DFIntUITextureHighMaxFrameJobCount": "2",
  "DFIntUITextureLowMaxFrameJobCount": "1",
  "DFIntUITextureMediumMaxSingleTextureMemoryMB": "2",
  "DFIntDynamicTextureManagerPrepareBudgetMicroSeconds": "250",
  "DFIntSseClientMaxFrameBufferKB": "64",
  "DFFlagPerformanceControlLowPowerTextureQualityEnabled": "True",
  "DFIntPerformanceControlLowPowerTextureQualityPercent": "25",
  "DFIntAnimationLodThrottleMaxFramesToSkip": "60",
  "DFIntAnimationParallelTimeBudgetUs": "250",
  "DFIntMaxLoadableAudioChannelCount": "2",
  "FIntDefaultAudioDecodeBufferSizeMs": "100",
  "DFFlagDebugMuteVoiceOutputThroughFmod": "True",
  "DFIntUITextureMediumMaxRenderTextureSize": "256",
  "DFIntCachedThreadLimit": "6",
  "FIntHumanoidParallelThreadMax": "2",
  "DFIntAssetProviderAssetCacheReadThreadCount": "1",
  "FIntMicroProfilerThreadLogMinimumBaseBufferKB": "4",
  "FIntFastClusterHumanoidWorstCaseGeometryDataBytes": "262144",
  "FIntAcousticSimulationPartCacheSize": "64",
  "FIntSuperClusterFastClusterMeshVertexSize": "16384",
  "FIntSuperClusterFastClusterSize": "256",
  "DFIntCdnMetadataCacheHardLimit": "64",
  "DFIntCdnMetadataCacheSoftLimit": "32",
  "FIntReducedTranscoderTextureDimensionMax": "64",
  "DFFlagFileCacheDisableFileBuffer": "True",
  "FIntRenderIGHandleBufferInitialSize": "64",
  "DFIntChatServiceCachedResultCount": "2",
  "DFIntAvatarMemoryTrackerUpdateIntervalMs": "30000",
  "DFFlagDisableMemoryHeapWalkForTelemetry": "True",
  "FIntRenderTextureTotalBudgetMB": "64",
  "FIntRenderTextureLoadingBudgetMB": "32",
  "FIntRenderTextureLoadingMaxMB": "16",
  "FIntRenderTextureLoadingMinMB": "4",
  "FIntRenderTextureOrphanMaxBudgetMB": "4",
  "FIntRenderTextureOrphanBudgetMB": "2",
  "FIntRenderTextureOrphanMinBudgetMB": "1",
  "FIntRenderTextureTotalBudgetCount": "1024",
  "FIntRenderTextureLoadingMaxCount": "512",
  "FIntUITextureMaxRenderTextureSize": "256",
  "FIntUITextureHighSingleTextureMemoryMB": "2",
  "FIntUITextureMediumSingleTextureMemoryMB": "2",
  "FIntUITextureLowSingleTextureMemoryMB": "1",
  "DFIntUITextureMediumMaxFrameJobCount": "1",
  "FIntDevGlyphAtlasWidth": "512",
  "FIntDevGlyphAtlasHeight": "512",
  "FIntMaxGlyphsPerTextLayout": "2048",
  "FIntRenderShadowMapDepthCacheRecycleFrames": "8",
  "FIntTerrainMaxBufferSizeBytes": "4194304",
  "FIntNavigationMaxMemoryForReadTerrainBytes": "4194304",
  "FIntVoxelBufferMaxSize": "2097152",
  "FIntGeometryBufferMaxBytesMesh": "524288",
  "FIntGeometryBufferMaxBytesFCSkinned": "524288",
  "FIntGeometryBufferMaxBytesFCStandard": "524288",
  "FIntGeometryBufferMaxBytesModel": "262144",
  "FIntGeometryBufferMaxBytesParts": "131072",
  "FIntFastClusterHumanoidWorstCaseBytes": "262144",
  "FIntAcousticSimulationTerrainCacheSize": "64",
  "FIntTerrainAtlasTileSize": "64",
  "FIntTerrainAtlasBorderSize": "4",
  "FIntLuauCodeGenMaxTotalSize": "33554432",
  "FIntLuauCodeGenBlockSize": "524288",
  "FIntAnimationParallelThreadMax": "2",
  "DFIntDebugVoxelJobManagerMaxThreads": "1",
  "DFIntAssetProviderAssetCacheReadFiberCount": "1",
  "DFIntAssetProviderCallbackExecutorThreadCount": "1",
  "FIntAnimationPlayerResidentAtlasBudget": "4",
  "FIntEmotesAnimationsPerPlayerCacheSize": "2",
  "FIntFmodSmallPoolSize": "256",
  "FIntFmodMediumPoolSize": "64",
  "FIntFmodLargePoolSize": "32",
  "FIntSoundLowMemoryMaxInMemoryLoaders": "2",
  "FIntMemCacheMapReserveSize": "256",
  "DFIntFileCacheReserveSize": "256",
  "DFIntNetworkStreamingBufferShrinkRetainSizePercent": "110",
  "DFIntMicroProfilerStreamMaxSizeMB": "1",
  "DFIntTelemetryBatchEventByteSizeThreshold": "65536",
  "DFIntTelemetryBatchRequestByteSizeThreshold": "131072"
}
JSON_EOF
)"
  say "${C_B}[1/3] FFlag${C_0}"
  if [ -d "$SMB/Delta" ]; then
    mkdir -p "$SMB/Delta/ClientSettings" 2>/dev/null && \
      printf '%s\n' "$json" > "$SMB/Delta/ClientSettings/ClientAppSettings.json" 2>/dev/null && \
      printf '  %-28s %s\n' "/sdcard/Delta" "OK (dùng chung cho Delta)"
  else
    printf '  %-28s %s\n' "/sdcard/Delta" "không có (bỏ qua)"
  fi
  local any=0
  while read -r pkg; do
    [ -n "$pkg" ] || continue
    any=1
    write_fflags "$pkg" "$json"
  done < <(roblox_pkgs)
  [ "$any" -eq 1 ] || warn "  Không thấy package Roblox nào. Cài Roblox/Delta rồi chạy lại."
}

# ------------------------------------------------------------ kernel (root) ---
KERN_KEYS="page-cluster swappiness vfs_cache_pressure watermark_boost_factor watermark_scale_factor dirty_expire_centisecs dirty_writeback_centisecs dirty_background_ratio dirty_ratio compaction_proactiveness stat_interval"

do_kernel() {
  say "${C_B}[2/3] Kernel${C_0}"
  if ! have_root; then
    warn "  Không có root -> bỏ qua phần này (vẫn dùng được FFlag + Luau)."
    return 0
  fi
  mkdir -p "$BACKUP_DIR"
  if [ ! -f "$BACKUP_DIR/vm.bak" ]; then
    : > "$BACKUP_DIR/vm.bak"
    for k in $KERN_KEYS; do
      [ -r "/proc/sys/vm/$k" ] && printf 'vm:%s=%s\n' "$k" "$(cat "/proc/sys/vm/$k")" >> "$BACKUP_DIR/vm.bak"
    done
  fi
  as_root "for k in page-cluster; do [ -w /proc/sys/vm/\$k ] && echo 0 > /proc/sys/vm/\$k; done
           [ -w /proc/sys/vm/swappiness ] && echo $SWAPPINESS > /proc/sys/vm/swappiness
           [ -w /proc/sys/vm/vfs_cache_pressure ] && echo 150 > /proc/sys/vm/vfs_cache_pressure
           [ -w /proc/sys/vm/watermark_boost_factor ] && echo 0 > /proc/sys/vm/watermark_boost_factor
           [ -w /proc/sys/vm/watermark_scale_factor ] && echo 50 > /proc/sys/vm/watermark_scale_factor
           true" >/dev/null 2>&1
  ok "  Đã chỉnh VM (swappiness=$SWAPPINESS, page-cluster=0, vfs_cache_pressure=150)"

  # swapfile
  if grep -q 'oc_swap.img' /proc/swaps 2>/dev/null; then
    ok "  Swapfile đã bật sẵn."
  else
    local free_mb
    free_mb="$(df -Pk /data/local/tmp 2>/dev/null | awk 'NR==2{print int($4/1024)}')"
    if [ -n "$free_mb" ] && [ "$free_mb" -gt $((SWAP_MB + 2048)) ]; then
      say "  Đang tạo swapfile ${SWAP_MB}MB (mất ~10-30s)..."
      as_root "f=/data/local/tmp/oc_swap.img
               [ -f \$f ] || (fallocate -l ${SWAP_MB}M \$f 2>/dev/null || dd if=/dev/zero of=\$f bs=1M count=${SWAP_MB} 2>/dev/null)
               chmod 600 \$f
               mkswap \$f >/dev/null 2>&1 && swapon \$f >/dev/null 2>&1 && echo OK" >/dev/null 2>&1
      if grep -q 'oc_swap.img' /proc/swaps 2>/dev/null; then ok "  Swapfile ${SWAP_MB}MB: OK"
      else err "  Swapfile không bật được (kernel/ROM chặn). Bỏ qua."; fi
    else
      warn "  /data/local/tmp không đủ chỗ trống (${free_mb:-?}MB) -> bỏ swapfile."
    fi
  fi

  # KSM: nhiều tab cùng asset -> chia sẻ trang nhớ
  if [ -w /sys/kernel/mm/ksm/run ]; then
    as_root "echo 1 > /sys/kernel/mm/ksm/run
             [ -w /sys/kernel/mm/ksm/sleep_millisecs ] && echo 100 > /sys/kernel/mm/ksm/sleep_millisecs
             [ -w /sys/kernel/mm/ksm/pages_to_scan ] && echo 2000 > /sys/kernel/mm/ksm/pages_to_scan
             true" >/dev/null 2>&1
    ok "  KSM: bật"
  else
    warn "  KSM: kernel không hỗ trợ"
  fi
}

# --------------------------------------------------------------- Luau in-game ---
do_lua() {
  say "${C_B}[3/3] Luau in-game (Peak Headless v8.3)${C_0}"
  local out="$SMB/oc_bridge/peak_headless_v8_3.lua"
  mkdir -p "$SMB/oc_bridge" 2>/dev/null
  sed -n '/^__LUA_B64__$/,/^__LUA_END__$/p' "$0" | sed '1d;$d' | base64 -d 2>/dev/null | gzip -d > "$out" 2>/dev/null
  if [ ! -s "$out" ]; then
    err "  Giải nén thất bại (thiếu base64/gzip?)."
    return 1
  fi
  ok "  Đã ghi: $out ($(wc -c < "$out") bytes)"
  local d n=0
  for d in "$SMB/Delta/autoexec" "$SMB/Wave/autoexec" "$SMB/Fluxus/autoexec" "$SMB/Zaka/autoexec" "$SMB/Cryptic/autoexec"; do
    if [ -d "$d" ]; then
      cp -f "$out" "$d/peak_headless.lua" 2>/dev/null && { ok "  -> $d/peak_headless.lua"; n=$((n+1)); }
    fi
  done
  if [ "$n" -eq 0 ]; then
    warn "  Không thấy thư mục autoexec của executor nào."
    warn "  Tự làm: mở executor -> Workspace/Files -> copy file trên vào thư mục autoexec."
  fi
  say "  Trong game, nếu cần tắt: getgenv().DuckkyOptiStop()"
}

# ------------------------------------------------------------------ status ---
do_status() {
  printf '%s\n' "${C_B}=== TRẠNG THÁI ===${C_0}"
  printf '%s\n' "RAM: $(free -m 2>/dev/null | awk 'NR==2{printf "dùng %sMB / %sMB", $3, $2}')"
  printf '%s\n' "Swap: $(free -m 2>/dev/null | awk 'NR==3{printf "%sMB / %sMB", $3, $2}')"
  printf '%-30s %-8s %-10s %-10s\n' PACKAGE PID RSS_MB SWAP_MB
  local p pkg
  while read -r pkg; do
    [ -n "$pkg" ] || continue
    p="$(pkg_pid "$pkg")"
    if [ -z "$p" ]; then
      printf '%-30s %-8s %-10s %-10s\n' "$pkg" "-" "-" "-"; continue
    fi
    printf '%-30s %-8s %-10s %-10s\n' "$pkg" "$p" \
      "$(awk '/^VmRSS/{printf "%d", $2/1024}' /proc/$p/status 2>/dev/null)" \
      "$(awk '/^VmSwap/{printf "%d", $2/1024}' /proc/$p/status 2>/dev/null)"
  done < <(roblox_pkgs)
  if have_root; then
    printf '%s\n' "KSM đang chạy: $(cat /sys/kernel/mm/ksm/run 2>/dev/null)"
    printf '%s\n' "Swap entries:"; grep -i swap /proc/swaps 2>/dev/null | sed 's/^/  /'
  fi
}

# ------------------------------------------------------------------ launch ---
do_launch() {
  local pkg="${1:-}" link="${2:-}"
  [ -n "$pkg" ] || pkg="$(roblox_pkgs | head -1)"
  [ -n "$pkg" ] || { err "Không tìm thấy package Roblox."; return 1; }
  local uri
  if [ -n "$link" ]; then
    case "$link" in
      roblox://*|robloxmobile://*) uri="$link" ;;
      *privateServerLinkCode=*|*linkCode=*)
        uri="roblox://placeId=${DEFAULT_PLACE_ID}&linkCode=$(printf '%s' "$link" | sed -n 's/.*[?&]\(privateServerLinkCode\|linkCode\)=\([^&]*\).*/\2/p')" ;;
      *) uri="roblox://placeId=${DEFAULT_PLACE_ID}&linkCode=${link}" ;;
    esac
  else
    uri="roblox://placeId=${DEFAULT_PLACE_ID}"
  fi
  say "Mở $pkg -> $uri"
  if have_root; then
    as_root "am force-stop $pkg; sleep 0.6; am start -p $pkg -a android.intent.action.VIEW -d '$uri'" >/dev/null 2>&1
  else
    am force-stop "$pkg" >/dev/null 2>&1; sleep 0.6
    am start -p "$pkg" -a android.intent.action.VIEW -d "$uri" >/dev/null 2>&1
  fi
  sleep 3
  say "PID: $(pkg_pid "$pkg" || echo 'chưa lên')"
}

# ----------------------------------------------------------------- restore ---
do_restore() {
  say "${C_B}Khôi phục${C_0}"
  local pkg
  while read -r pkg; do
    [ -n "$pkg" ] || continue
    rm -f "$SMB/Android/data/$pkg/files/ClientSettings/ClientAppSettings.json" 2>/dev/null
    rm -f "$SMB/Android/data/$pkg/files/Delta/ClientSettings/ClientAppSettings.json" 2>/dev/null
    rm -f "$SMB/Android/data/$pkg/files/gloop/external/ClientSettings/ClientAppSettings.json" 2>/dev/null
    if have_root; then
      as_root "rm -f /data/data/$pkg/files/ClientSettings/ClientAppSettings.json /data/data/$pkg/files/exe/ClientSettings/ClientAppSettings.json" >/dev/null 2>&1
    fi
    ok "  $pkg: đã xoá FFlag"
  done < <(roblox_pkgs)
  rm -f "$SMB/Delta/ClientSettings/ClientAppSettings.json" 2>/dev/null
  if have_root; then
    if [ -f "$BACKUP_DIR/vm.bak" ]; then
      local line k v
      while IFS= read -r line; do
        k="${line#vm:}"; k="${k%%=*}"; v="${line#*=}"
        as_root "[ -w /proc/sys/vm/$k ] && echo $v > /proc/sys/vm/$k" >/dev/null 2>&1
      done < "$BACKUP_DIR/vm.bak"
      ok "  VM: đã trả lại giá trị gốc"
    fi
    if grep -q 'oc_swap.img' /proc/swaps 2>/dev/null; then
      as_root "swapoff /data/local/tmp/oc_swap.img; rm -f /data/local/tmp/oc_swap.img" >/dev/null 2>&1
      ok "  Swapfile: đã tắt và xoá"
    fi
    as_root "[ -w /sys/kernel/mm/ksm/run ] && echo 0 > /sys/kernel/mm/ksm/run" >/dev/null 2>&1
    ok "  KSM: tắt"
  fi
  say "Xong. Khởi động lại app Roblox/Delta để chắc chắn."
}

usage() { sed -n '2,40p' "$0" | sed 's/^# \{0,1\}//'; }

case "${1:-apply}" in
  apply)   do_fflags; echo; do_kernel; echo; do_lua; echo; ok "Hoàn tất. Đo lại bằng: bash $0 status";;
  fflags)  do_fflags;;
  kernel)  do_kernel;;
  lua)     do_lua;;
  status)  do_status;;
  launch)  shift; do_launch "${1:-}" "${2:-}";;
  restore) do_restore;;
  help|-h|--help) usage;;
  *) err "Không hiểu lệnh: $1"; usage; exit 1;;
esac
__RC=$?
# dữ liệu nhúng nằm dưới đây - script dừng trước khi chạm tới
exit $__RC


# ---- dữ liệu nhúng (không sửa tay phần dưới) ----
__LUA_B64__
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
R0bOA0rWO4nCfwMIZqzIj7cCAA==
__LUA_END__
