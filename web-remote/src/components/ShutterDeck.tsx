import * as React from "react"
import { CameraIcon, GlassesIcon, PauseIcon, PlayIcon } from "lucide-react"

import { Badge } from "@/components/ui/badge"
import { Button } from "@/components/ui/button"
import { Slider } from "@/components/ui/slider"
import { ToggleGroup, ToggleGroupItem } from "@/components/ui/toggle-group"
import {
  Tooltip,
  TooltipContent,
  TooltipTrigger,
} from "@/components/ui/tooltip"
import { type CameraStatusSnapshot, isPhotoMediaKind } from "@/lib/cameraApi"
import { cn } from "@/lib/utils"

interface ShutterDeckProps {
  camera: CameraStatusSnapshot
  onShutterPress: () => void
  onPauseToggle: () => void
  onCapturePhoto: () => void
  onZoomChange: (zoom: number) => void
}

const ZOOM_STOPS = [0.5, 1, 2, 3] as const

export function ShutterDeck({
  camera,
  onShutterPress,
  onPauseToggle,
  onCapturePhoto,
  onZoomChange,
}: ShutterDeckProps) {
  const isRec = camera.isRecording
  const isPaused = camera.isPaused
  const isActive = isRec || isPaused
  const is3D = camera.isCapturingSpatial3D
  const isPhotoMode = isPhotoMediaKind(camera.mediaKind) && !isActive
  const manualZoom = camera.supportsManualZoom !== false
  const minZoom = camera.supportsUltraWideZoom === false ? 1.0 : 0.5
  const zoomNum = Number(camera.zoomFactor || 1.0)

  const activeStop =
    zoomNum > 3.05
      ? "3"
      : String(
          ZOOM_STOPS.find((s) => Math.abs(zoomNum - s) < 0.08) ?? ""
        )

  // Horizontal swipe-scrub across the zoom pill bar (mirrors iPhone Camera zoom wheel gesture!)
  const scrubRef = React.useRef<{
    startX: number
    startZoom: number
    dragging: boolean
  } | null>(null)
  const lastScrubEmitRef = React.useRef(0)

  const handleZoomBarPointerDown = (e: React.PointerEvent<HTMLDivElement>) => {
    if (!manualZoom) return
    scrubRef.current = {
      startX: e.clientX,
      startZoom: zoomNum,
      dragging: false,
    }
  }

  const handleZoomBarPointerMove = (e: React.PointerEvent<HTMLDivElement>) => {
    const s = scrubRef.current
    if (!s || !manualZoom) return
    const dx = e.clientX - s.startX
    if (!s.dragging && Math.abs(dx) > 8) {
      s.dragging = true
      e.currentTarget.setPointerCapture(e.pointerId)
    }
    if (!s.dragging) return
    const now = performance.now()
    if (now - lastScrubEmitRef.current < 50) return
    lastScrubEmitRef.current = now
    const factor = Math.pow(2, dx / 90)
    const next = Math.round(Math.min(10, Math.max(minZoom, s.startZoom * factor)) * 10) / 10
    onZoomChange(next)
  }

  const handleZoomBarPointerUp = () => {
    scrubRef.current = null
  }

  return (
    <div className="flex flex-wrap items-center justify-between gap-4 rounded-xl border bg-card p-3.5 sm:px-4">
      {/* Left: Hardware Shutter Cluster (identical geometry & tally rules to iOS + Watch) */}
      <div className="mx-auto flex items-center gap-3.5 sm:mx-0">
        <Tooltip>
          <TooltipTrigger
            render={
              <Button
                variant={isPaused ? "secondary" : "outline"}
                size="icon-lg"
                className={cn(
                  "size-11 rounded-full",
                  isPaused && "border-[var(--optic-amber)] text-[var(--optic-amber)]"
                )}
                disabled={!isActive}
                onClick={onPauseToggle}
                aria-label={isPaused ? "恢復錄影" : "暫停錄影"}
              />
            }
          >
            {isPaused ? <PlayIcon /> : <PauseIcon />}
          </TooltipTrigger>
          <TooltipContent>{isPaused ? "恢復錄影" : "暫停錄影"}</TooltipContent>
        </Tooltip>

        {/* 68×68 Tactile Shutter Ring — Strict Tally Red Exclusivity Rule */}
        <button
          type="button"
          onClick={onShutterPress}
          aria-label={
            isActive
              ? "停止並存檔錄影"
              : isPhotoMode
                ? "拍攝空間或 2D 照片"
                : "開始錄影"
          }
          className={cn(
            "relative flex size-[68px] shrink-0 items-center justify-center rounded-full border-[3.5px] bg-transparent transition-transform active:scale-95 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-ring",
            isRec
              ? "border-[var(--tally-red)]"
              : isPaused
                ? "border-[var(--optic-amber)]"
                : is3D
                  ? "border-[var(--optical-teal)]"
                  : "border-foreground"
          )}
        >
          <span
            className={cn(
              "flex items-center justify-center transition-all duration-150",
              isRec
                ? "size-6 rounded-[6px] bg-[var(--tally-red)]"
                : isPaused
                  ? "size-6 rounded-[6px] bg-foreground"
                  : "size-12 rounded-full bg-foreground text-background"
            )}
          >
            {!isActive &&
              (is3D ? (
                <span className="flex flex-col items-center leading-none">
                  <GlassesIcon className="size-4" />
                  <span className="text-[10px] font-bold tracking-tight">3D</span>
                </span>
              ) : isPhotoMode ? (
                <CameraIcon className="size-5" />
              ) : (
                <span className="text-[11px] font-bold tracking-tight">REC</span>
              ))}
          </span>
        </button>

        <Tooltip>
          <TooltipTrigger
            render={
              <Button
                variant="outline"
                size="icon-lg"
                className="size-11 rounded-full"
                onClick={onCapturePhoto}
                aria-label="拍攝 12MP 空間／2D 照片"
              />
            }
          >
            <CameraIcon />
          </TooltipTrigger>
          <TooltipContent>拍攝 12MP 照片（錄影中可拍）</TooltipContent>
        </Tooltip>
      </div>

      {/* Right: Unified Zoom Bar (mirrors iOS .5 · 1 · 2 · 3 + 10× & Spatial 1× Lock Badge) */}
      <div className="flex min-w-0 basis-full flex-1 flex-col gap-2 sm:basis-auto sm:min-w-[200px]">
        <div className="flex items-center justify-between gap-2">
          <span className="text-xs font-semibold tabular-nums text-foreground">
            焦段{" "}
            <span className="font-mono">{zoomNum.toFixed(1)}×</span>
          </span>
          {!manualZoom ? (
            <Badge
              variant="outline"
              className="gap-1 border-[var(--optical-teal)]/60 text-[var(--optical-teal)]"
            >
              <GlassesIcon className="size-3" />
              Vision Pro 1× 鎖定
            </Badge>
          ) : (
            <span className="text-[11px] tabular-nums text-muted-foreground">
              {minZoom}× – 10.0×
            </span>
          )}
        </div>

        <div
          className="flex flex-wrap items-center gap-2 touch-pan-y select-none cursor-ew-resize"
          onPointerDown={handleZoomBarPointerDown}
          onPointerMove={handleZoomBarPointerMove}
          onPointerUp={handleZoomBarPointerUp}
          onPointerCancel={handleZoomBarPointerUp}
          title="點擊切換焦段，或左右拖曳連續變焦（0.5×–10×）"
        >
          <ToggleGroup
            variant="outline"
            size="sm"
            spacing={1}
            value={activeStop ? [activeStop] : []}
            onValueChange={(vals) => {
              const first = vals[0]
              if (first) onZoomChange(Number(first))
            }}
            aria-label="常用焦段切換"
          >
            {ZOOM_STOPS.map((stop) => {
              const disabled =
                !manualZoom || (stop < 1 && camera.supportsUltraWideZoom === false)
              const label =
                stop === 0.5
                  ? ".5"
                  : stop === 1
                    ? "1×"
                    : stop === 3 && zoomNum > 3.05
                      ? `${zoomNum.toFixed(1)}×`
                      : String(stop)
              return (
                <ToggleGroupItem
                  key={stop}
                  value={String(stop)}
                  disabled={disabled}
                  className="min-w-10 rounded-full font-mono text-xs tabular-nums data-pressed:border-[var(--optic-amber)] data-pressed:bg-[var(--optic-amber)]/15 data-pressed:text-[var(--optic-amber)]"
                >
                  {label}
                </ToggleGroupItem>
              )
            })}
          </ToggleGroup>
        </div>

        <Slider
          min={minZoom}
          max={10}
          step={0.1}
          disabled={!manualZoom}
          value={[zoomNum]}
          onValueChange={(vals) => {
            const v = Array.isArray(vals) ? vals[0] : vals
            if (typeof v === "number") onZoomChange(v)
          }}
          aria-label="連續變焦 0.5x 至 10x"
        />
      </div>
    </div>
  )
}
