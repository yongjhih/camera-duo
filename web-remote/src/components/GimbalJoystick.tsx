import * as React from "react"
import {
  ChevronDownIcon,
  ChevronLeftIcon,
  ChevronRightIcon,
  ChevronUpIcon,
  CircleDotIcon,
  MoveIcon,
} from "lucide-react"

import { Badge } from "@/components/ui/badge"
import { Button } from "@/components/ui/button"
import { Card, CardContent } from "@/components/ui/card"
import {
  Tooltip,
  TooltipContent,
  TooltipTrigger,
} from "@/components/ui/tooltip"
import { type DockKitStatus } from "@/lib/cameraApi"
import { cn } from "@/lib/utils"

interface GimbalJoystickProps {
  dockKit: DockKitStatus
  isDocked: boolean
  onVelocity: (yawRadPerSec: number, pitchRadPerSec: number) => void
  onRecenter: () => void
}

const MAX_RADIUS_PX = 38
const DEADZONE = 0.12
const MAX_YAW_RAD = 0.85
const MAX_PITCH_RAD = 0.65

function applyCurve(norm: number, maxSpeed: number): number {
  const mag = Math.abs(norm)
  if (mag < DEADZONE) return 0
  const scaled = (mag - DEADZONE) / (1 - DEADZONE)
  return Math.sign(norm) * Math.pow(scaled, 1.35) * maxSpeed
}

export function GimbalJoystick({
  dockKit,
  isDocked,
  onVelocity,
  onRecenter,
}: GimbalJoystickProps) {
  const padRef = React.useRef<HTMLDivElement | null>(null)
  const draggingRef = React.useRef(false)
  const activePointerIdRef = React.useRef<number | null>(null)
  const lastEmitAtRef = React.useRef(0)
  const heartbeatRef = React.useRef<number | null>(null)
  const currentVelRef = React.useRef<{ yaw: number; pitch: number }>({
    yaw: 0,
    pitch: 0,
  })

  const [offset, setOffset] = React.useState<{ x: number; y: number }>({
    x: 0,
    y: 0,
  })
  const [active, setActive] = React.useState(false)
  const [velocity, setVelocity] = React.useState<{ yaw: number; pitch: number }>(
    { yaw: 0, pitch: 0 }
  )

  const emitVelocity = React.useCallback(
    (yaw: number, pitch: number, force = false) => {
      const now = performance.now()
      if (!force && now - lastEmitAtRef.current < 90) return
      lastEmitAtRef.current = now
      onVelocity(Number(yaw.toFixed(3)), Number(pitch.toFixed(3)))
    },
    [onVelocity]
  )

  const stopHeartbeat = React.useCallback(() => {
    if (heartbeatRef.current !== null) {
      window.clearInterval(heartbeatRef.current)
      heartbeatRef.current = null
    }
  }, [])

  const releaseStick = React.useCallback(() => {
    stopHeartbeat()
    const el = padRef.current
    const pid = activePointerIdRef.current
    if (el && pid !== null) {
      try {
        if (el.hasPointerCapture(pid)) el.releasePointerCapture(pid)
      } catch {}
    }
    activePointerIdRef.current = null
    if (!draggingRef.current) return
    draggingRef.current = false
    currentVelRef.current = { yaw: 0, pitch: 0 }
    setActive(false)
    setOffset({ x: 0, y: 0 })
    setVelocity({ yaw: 0, pitch: 0 })
    emitVelocity(0, 0, true)
  }, [emitVelocity, stopHeartbeat])

  // Global bulletproof release listeners so thumbstick NEVER sticks when mouse/touch leaves element or window blurs
  React.useEffect(() => {
    if (!active) return
    const handleGlobalUp = () => releaseStick()
    window.addEventListener("pointerup", handleGlobalUp, true)
    window.addEventListener("pointercancel", handleGlobalUp, true)
    window.addEventListener("mouseup", handleGlobalUp, true)
    window.addEventListener("touchend", handleGlobalUp, true)
    window.addEventListener("blur", handleGlobalUp)
    return () => {
      window.removeEventListener("pointerup", handleGlobalUp, true)
      window.removeEventListener("pointercancel", handleGlobalUp, true)
      window.removeEventListener("mouseup", handleGlobalUp, true)
      window.removeEventListener("touchend", handleGlobalUp, true)
      window.removeEventListener("blur", handleGlobalUp)
    }
  }, [active, releaseStick])

  React.useEffect(() => () => stopHeartbeat(), [stopHeartbeat])

  const updateFromClientPoint = React.useCallback(
    (clientX: number, clientY: number) => {
      const el = padRef.current
      if (!el) return
      const rect = el.getBoundingClientRect()
      const cx = rect.left + rect.width / 2
      const cy = rect.top + rect.height / 2
      let dx = clientX - cx
      let dy = clientY - cy
      const dist = Math.hypot(dx, dy)
      if (dist > MAX_RADIUS_PX) {
        const ratio = MAX_RADIUS_PX / dist
        dx *= ratio
        dy *= ratio
      }
      setOffset({ x: dx, y: dy })

      // Right = +yaw, Up (-dy) = +pitch
      const normX = dx / MAX_RADIUS_PX
      const normY = -dy / MAX_RADIUS_PX
      const yaw = applyCurve(normX, MAX_YAW_RAD)
      const pitch = applyCurve(normY, MAX_PITCH_RAD)
      currentVelRef.current = { yaw, pitch }
      setVelocity({ yaw, pitch })
      emitVelocity(yaw, pitch, false)
    },
    [emitVelocity]
  )

  const startStickDrag = (e: React.PointerEvent<HTMLDivElement>) => {
    if (e.button !== 0 && e.pointerType === "mouse") return
    e.preventDefault()
    draggingRef.current = true
    activePointerIdRef.current = e.pointerId
    try {
      e.currentTarget.setPointerCapture(e.pointerId)
    } catch {}
    setActive(true)
    updateFromClientPoint(e.clientX, e.clientY)

    // Keep sending velocity heartbeat every 160ms while held stationary off-center
    // so DockKit's 380ms deadman watchdog keeps moving smoothly until release!
    stopHeartbeat()
    heartbeatRef.current = window.setInterval(() => {
      if (!draggingRef.current) return
      const { yaw, pitch } = currentVelRef.current
      if (Math.abs(yaw) > 0.005 || Math.abs(pitch) > 0.005) {
        emitVelocity(yaw, pitch, true)
      }
    }, 160)
  }

  const connected = dockKit.isDocked || isDocked
  const needsGreenRing = connected && dockKit.trackingButtonEnabled === false
  const readyForJoystick = connected && dockKit.trackingButtonEnabled === true

  return (
    <Card className="border bg-card">
      <CardContent className="flex items-center justify-between gap-4 p-3.5 sm:px-4">
        <div className="flex min-w-0 flex-1 flex-col gap-1.5">
          <div className="flex flex-wrap items-center gap-2">
            <span className="inline-flex items-center gap-1.5 text-sm font-semibold text-foreground">
              <MoveIcon className="size-3.5 text-primary" />
              DockKit 雲台搖桿
            </span>
            <Badge
              variant={connected ? "secondary" : "outline"}
              className="text-[11px]"
            >
              {dockKit.isDocked
                ? dockKit.accessoryName || "DockKit 已連線"
                : isDocked
                  ? "DockKit 已連線"
                  : "待接雲台"}
            </Badge>
            {needsGreenRing && (
              <Badge
                variant="outline"
                className="border-amber-500/45 bg-amber-500/10 text-[11px] text-amber-700 dark:text-amber-300"
              >
                請先開啟穩定器綠燈
              </Badge>
            )}
            {readyForJoystick && (
              <Badge
                variant="outline"
                className="border-[var(--optical-teal)]/45 bg-[var(--optical-teal)]/10 text-[11px] text-[var(--optical-teal)]"
              >
                {active ? "手動操控中" : "搖桿待命（手動）"}
              </Badge>
            )}
          </div>

          <p className="text-xs text-muted-foreground">
            {needsGreenRing
              ? "Flow 3 Pro 硬體需先開啟機身綠燈環才會解鎖馬達控制；開啟後會維持靜止待命，不會自動亂轉。"
              : "按住拖曳蘑菇頭平移／俯仰，鬆手即停；未點選目標前不會自動亂轉。"}
          </p>

          <div className="flex flex-wrap items-center gap-2 pt-0.5">
            <Tooltip>
              <TooltipTrigger
                render={
                  <Button
                    variant="outline"
                    size="xs"
                    onClick={onRecenter}
                    aria-label="雲台回正"
                  />
                }
              >
                <CircleDotIcon data-icon="inline-start" />
                雲台回正
              </TooltipTrigger>
              <TooltipContent>將 DockKit 雲台回到中心位置</TooltipContent>
            </Tooltip>

            <span className="font-mono text-[11px] tabular-nums text-muted-foreground">
              {active
                ? `Y ${velocity.yaw >= 0 ? "+" : ""}${velocity.yaw.toFixed(2)} · P ${velocity.pitch >= 0 ? "+" : ""}${velocity.pitch.toFixed(2)}`
                : "Standby · 0.00 rad/s"}
            </span>
          </div>
        </div>

        {/* Virtual Analog Thumbstick (蘑菇頭) */}
        <div
          ref={padRef}
          tabIndex={0}
          aria-label="DockKit 雲台蘑菇頭搖桿：按住拖曳控制方向，鬆手歸中停止"
          onPointerDown={startStickDrag}
          onPointerMove={(e) => {
            if (!draggingRef.current) return
            if (
              activePointerIdRef.current !== null &&
              e.pointerId !== activePointerIdRef.current
            ) {
              return
            }
            e.preventDefault()
            updateFromClientPoint(e.clientX, e.clientY)
          }}
          onPointerUp={releaseStick}
          onPointerCancel={releaseStick}
          onLostPointerCapture={releaseStick}
          onKeyDown={(e) => {
            if (e.key === "ArrowLeft") onVelocity(-0.45, 0)
            else if (e.key === "ArrowRight") onVelocity(0.45, 0)
            else if (e.key === "ArrowUp") onVelocity(0, 0.35)
            else if (e.key === "ArrowDown") onVelocity(0, -0.35)
            else if (e.key === "Enter" || e.key === " ") {
              e.preventDefault()
              onRecenter()
            }
          }}
          onKeyUp={() => onVelocity(0, 0)}
          className={cn(
            "relative flex size-[124px] shrink-0 cursor-grab touch-none select-none items-center justify-center rounded-full border bg-muted/60 transition-colors active:cursor-grabbing",
            active
              ? "border-[var(--optical-teal)] bg-muted"
              : "border-border hover:border-foreground/30"
          )}
        >
          {/* Inner alignment ring & directional chevrons */}
          <div className="pointer-events-none absolute inset-4 rounded-full border border-dashed border-foreground/15" />
          <ChevronUpIcon
            className={cn(
              "pointer-events-none absolute top-1.5 size-3.5 transition-colors",
              velocity.pitch > 0.05 ? "text-[var(--optical-teal)]" : "text-muted-foreground/55"
            )}
          />
          <ChevronDownIcon
            className={cn(
              "pointer-events-none absolute bottom-1.5 size-3.5 transition-colors",
              velocity.pitch < -0.05 ? "text-[var(--optical-teal)]" : "text-muted-foreground/55"
            )}
          />
          <ChevronLeftIcon
            className={cn(
              "pointer-events-none absolute left-1.5 size-3.5 transition-colors",
              velocity.yaw < -0.05 ? "text-[var(--optical-teal)]" : "text-muted-foreground/55"
            )}
          />
          <ChevronRightIcon
            className={cn(
              "pointer-events-none absolute right-1.5 size-3.5 transition-colors",
              velocity.yaw > 0.05 ? "text-[var(--optical-teal)]" : "text-muted-foreground/55"
            )}
          />

          {/* Draggable Thumbstick Puck (44×44 HIG touch target) */}
          <div
            className={cn(
              "pointer-events-none flex size-11 items-center justify-center rounded-full border-2 shadow-sm",
              active
                ? "border-[var(--optical-teal)] bg-[var(--optical-teal)] text-[#061317] transition-none"
                : "border-foreground/30 bg-card text-foreground transition-transform duration-150 ease-out"
            )}
            style={{
              transform: `translate3d(${offset.x}px, ${offset.y}px, 0)`,
            }}
          >
            <span
              className={cn(
                "size-2.5 rounded-full",
                active ? "bg-[#061317]" : "bg-[var(--optical-teal)]"
              )}
            />
          </div>
        </div>
      </CardContent>
    </Card>
  )
}
