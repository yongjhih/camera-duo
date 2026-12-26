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

const MAX_RADIUS_PX = 34
const DEADZONE = 0.12
const MAX_YAW_RAD = 0.85
const MAX_PITCH_RAD = 0.65

function applyCurve(norm: number, maxSpeed: number): number {
  const mag = Math.abs(norm)
  if (mag < DEADZONE) return 0
  const scaled = (mag - DEADZONE) / (1 - DEADZONE)
  return Math.sign(norm) * Math.pow(scaled, 1.45) * maxSpeed
}

export function GimbalJoystick({
  dockKit,
  isDocked,
  onVelocity,
  onRecenter,
}: GimbalJoystickProps) {
  const padRef = React.useRef<HTMLDivElement | null>(null)
  const draggingRef = React.useRef(false)
  const lastEmitAtRef = React.useRef(0)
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
      if (!force && now - lastEmitAtRef.current < 95) return
      lastEmitAtRef.current = now
      onVelocity(
        Number(yaw.toFixed(3)),
        Number(pitch.toFixed(3))
      )
    },
    [onVelocity]
  )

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
      setVelocity({ yaw, pitch })
      emitVelocity(yaw, pitch, false)
    },
    [emitVelocity]
  )

  const releaseStick = React.useCallback(() => {
    if (!draggingRef.current) return
    draggingRef.current = false
    setActive(false)
    setOffset({ x: 0, y: 0 })
    setVelocity({ yaw: 0, pitch: 0 })
    emitVelocity(0, 0, true)
  }, [emitVelocity])

  const connected = dockKit.isDocked || isDocked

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
          </div>

          <p className="text-xs text-muted-foreground">
            拖曳蘑菇頭連續平移／俯仰，放開自動停止；雙擊或按回正歸位。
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
                ? `Yaw ${velocity.yaw >= 0 ? "+" : ""}${velocity.yaw.toFixed(2)} · Pitch ${velocity.pitch >= 0 ? "+" : ""}${velocity.pitch.toFixed(2)}`
                : "Standby · 0.00 rad/s"}
            </span>
          </div>
        </div>

        {/* Virtual Analog Thumbstick (蘑菇頭) */}
        <div
          ref={padRef}
          role="slider"
          tabIndex={0}
          aria-label="DockKit 雲台蘑菇頭搖桿：拖曳控制方向，雙擊回正"
          aria-valuemin={-1}
          aria-valuemax={1}
          aria-valuenow={Number((offset.x / MAX_RADIUS_PX).toFixed(2))}
          onDoubleClick={onRecenter}
          onPointerDown={(e) => {
            e.preventDefault()
            e.currentTarget.setPointerCapture(e.pointerId)
            draggingRef.current = true
            setActive(true)
            updateFromClientPoint(e.clientX, e.clientY)
          }}
          onPointerMove={(e) => {
            if (!draggingRef.current) return
            e.preventDefault()
            updateFromClientPoint(e.clientX, e.clientY)
          }}
          onPointerUp={releaseStick}
          onPointerCancel={releaseStick}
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
            "relative flex size-[112px] shrink-0 touch-none select-none items-center justify-center rounded-full border bg-muted/60 transition-colors",
            active
              ? "border-[var(--optical-teal)] bg-muted"
              : "border-border hover:border-foreground/30"
          )}
        >
          {/* Inner alignment ring & directional ticks */}
          <div className="pointer-events-none absolute inset-4 rounded-full border border-dashed border-foreground/15" />
          <ChevronUpIcon className="pointer-events-none absolute top-1.5 size-3 text-muted-foreground/60" />
          <ChevronDownIcon className="pointer-events-none absolute bottom-1.5 size-3 text-muted-foreground/60" />
          <ChevronLeftIcon className="pointer-events-none absolute left-1.5 size-3 text-muted-foreground/60" />
          <ChevronRightIcon className="pointer-events-none absolute right-1.5 size-3 text-muted-foreground/60" />

          {/* Draggable Thumbstick Puck (44×44 HIG touch target) */}
          <div
            className={cn(
              "pointer-events-none flex size-11 items-center justify-center rounded-full border-2 shadow-sm",
              active
                ? "border-[var(--optical-teal)] bg-[var(--optical-teal)] text-[#061317] transition-none"
                : "border-foreground/30 bg-card text-foreground transition-transform duration-200 ease-out"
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
