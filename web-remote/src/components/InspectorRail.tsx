import {
  ArrowDownIcon,
  ArrowLeftIcon,
  ArrowRightIcon,
  ArrowUpIcon,
  CameraIcon,
  CircleDotIcon,
  CrosshairIcon,
  EyeIcon,
  FilmIcon,
  FlashlightIcon,
  LockIcon,
  MoonIcon,
  ShieldIcon,
  SlidersHorizontalIcon,
  TerminalIcon,
  Trash2Icon,
  VideoIcon,
} from "lucide-react"

import { Badge } from "@/components/ui/badge"
import { Button } from "@/components/ui/button"
import {
  Card,
  CardContent,
  CardHeader,
  CardTitle,
} from "@/components/ui/card"
import { Field, FieldGroup, FieldLabel } from "@/components/ui/field"
import { ScrollArea } from "@/components/ui/scroll-area"
import {
  Select,
  SelectContent,
  SelectGroup,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select"
import { Separator } from "@/components/ui/separator"
import { Slider } from "@/components/ui/slider"
import { Switch } from "@/components/ui/switch"
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs"
import {
  CAPTURE_PROFILES,
  type CameraStatusSnapshot,
  type CinemaStatus,
  type DockKitStatus,
} from "@/lib/cameraApi"

interface InspectorRailProps {
  camera: CameraStatusSnapshot
  cinema: CinemaStatus
  dockKit: DockKitStatus
  logs: string[]
  onClearLogs: () => void
  onSendCommand: (payload: Record<string, unknown>) => void
}

const SHUTTER_ANGLES = [
  { value: "auto", label: "Auto" },
  { value: "180", label: "180°（電影標準）" },
  { value: "90", label: "90°（高速清晰）" },
  { value: "270", label: "270°（低光）" },
  { value: "360", label: "360°（最大進光）" },
]

const WB_PRESETS = [
  { value: "auto", label: "Auto AWB" },
  { value: "3200", label: "3200K 鎢絲" },
  { value: "5600", label: "5600K 日光" },
  { value: "6500", label: "6500K 陰天" },
]

const LANGUAGES = [
  { value: "zh-Hant", label: "繁體中文" },
  { value: "en", label: "English" },
  { value: "ja", label: "日本語" },
  { value: "ko", label: "한국어" },
]

const APP_SETTINGS_LIST: Array<{
  key: keyof CameraStatusSnapshot
  label: string
  desc: string
}> = [
  {
    key: "autoDimScreenDuringRecording",
    label: "錄影自動漸暗（5m Backoff）",
    desc: "降低 OLED 發熱並延長 4K HDR 續航",
  },
  {
    key: "autoDisableEISForCooling",
    label: "高溫自動降載 EIS",
    desc: "溫控升高時優先保住錄影不中斷",
  },
  {
    key: "autoLockDarkScreenEnabled",
    label: "進入暗屏自動上鎖",
    desc: "鎖定觸控與實體鍵防口袋誤觸",
  },
  {
    key: "doubleKnockToWakeEnabled",
    label: "輕敲兩下喚醒",
    desc: "預設關閉以節省 IMU 功耗",
  },
  {
    key: "blowToWakeEnabled",
    label: "吹氣喚醒觀景窗",
    desc: "免觸控喚醒 Always-On 暗屏",
  },
  {
    key: "autoSaveToPhotos",
    label: "自動存入 Apple 照片",
    desc: "2 秒分段封裝確保任何狀態不漏檔",
  },
]

export function InspectorRail({
  camera,
  cinema,
  dockKit,
  logs,
  onClearLogs,
  onSendCommand,
}: InspectorRailProps) {
  const brightPct = Math.round((camera.previewBrightness ?? 1) * 100)
  const evVal = Number(camera.exposureBiasEV ?? 0)
  const torchLabels: Record<string, string> = {
    off: "關",
    auto: "自動",
    on: "常亮",
  }
  const nextTorch = () => {
    const order = ["off", "auto", "on"]
    const idx = order.indexOf(camera.torchMode || "off")
    return order[(idx + 1) % order.length]
  }
  const isLog = cinema?.colorSpace === "appleLog"

  const profileItems = CAPTURE_PROFILES.map((p) => ({
    value: p.value,
    label: p.label,
  }))

  return (
    <Card className="border bg-card">
      <Tabs defaultValue="capture" className="gap-0">
        <CardHeader className="border-b pb-3">
          <div className="flex items-center justify-between gap-2">
            <CardTitle className="text-sm font-semibold">控制台</CardTitle>
            <Badge variant="outline" className="font-mono text-[11px] tabular-nums">
              {camera.isLandscape ? "16:9 橫向" : "9:16 直向"}
            </Badge>
          </div>
          <TabsList className="mt-2 grid w-full grid-cols-4">
            <TabsTrigger value="capture" className="text-xs">
              <SlidersHorizontalIcon className="size-3.5" />
              拍攝
            </TabsTrigger>
            <TabsTrigger value="cinema" className="text-xs">
              <FilmIcon className="size-3.5" />
              電影
            </TabsTrigger>
            <TabsTrigger value="settings" className="text-xs">
              設定
            </TabsTrigger>
            <TabsTrigger value="logs" className="text-xs">
              <TerminalIcon className="size-3.5" />
              記錄
            </TabsTrigger>
          </TabsList>
        </CardHeader>

        <CardContent className="pt-4">
          {/* TAB 1: Capture & Viewfinder Controls */}
          <TabsContent value="capture" className="mt-0 flex flex-col gap-4">
            <FieldGroup>
              <Field>
                <FieldLabel>拍攝規格（Route A / Route B）</FieldLabel>
                <Select
                  items={profileItems}
                  value={camera.activeProfileId}
                  onValueChange={(val) => {
                    if (val) onSendCommand({ action: "profile", profileId: val })
                  }}
                >
                  <SelectTrigger className="w-full" aria-label="選擇拍攝規格">
                    <SelectValue />
                  </SelectTrigger>
                  <SelectContent>
                    <SelectGroup>
                      {CAPTURE_PROFILES.map((p) => (
                        <SelectItem key={p.value} value={p.value}>
                          {p.label}
                        </SelectItem>
                      ))}
                    </SelectGroup>
                  </SelectContent>
                </Select>
              </Field>

              <Field>
                <div className="flex items-center justify-between gap-2">
                  <FieldLabel>觀景窗亮度</FieldLabel>
                  <span className="font-mono text-xs tabular-nums text-muted-foreground">
                    {brightPct <= 2
                      ? "Always-On 0%"
                      : `${brightPct}%${camera.isPreviewBrightnessLocked ? " · 鎖定" : ""}`}
                  </span>
                </div>
                <Slider
                  min={0}
                  max={1}
                  step={0.05}
                  value={[camera.previewBrightness ?? 1]}
                  onValueChange={(vals) => {
                    const v = Array.isArray(vals) ? vals[0] : vals
                    if (typeof v === "number") {
                      onSendCommand({ action: "controls", previewBrightness: v })
                    }
                  }}
                  aria-label="觀景窗亮度"
                />
              </Field>

              <Field>
                <div className="flex items-center justify-between gap-2">
                  <FieldLabel>曝光補償 EV</FieldLabel>
                  <span className="font-mono text-xs tabular-nums text-muted-foreground">
                    {evVal >= 0 ? "+" : ""}
                    {evVal.toFixed(1)} EV
                  </span>
                </div>
                <Slider
                  min={-2}
                  max={2}
                  step={0.1}
                  value={[evVal]}
                  onValueChange={(vals) => {
                    const v = Array.isArray(vals) ? vals[0] : vals
                    if (typeof v === "number") {
                      onSendCommand({ action: "controls", exposureBiasEV: v })
                    }
                  }}
                  aria-label="曝光補償 EV"
                />
              </Field>
            </FieldGroup>

            <Separator />

            <div className="grid grid-cols-2 gap-2">
              <Button
                variant={camera.isPreviewBlackoutActive ? "default" : "outline"}
                size="sm"
                className="justify-start"
                onClick={() =>
                  onSendCommand({
                    action: "controls",
                    viewfinderBlackout: !camera.isPreviewBlackoutActive,
                  })
                }
              >
                <MoonIcon data-icon="inline-start" />
                {camera.isPreviewBlackoutActive ? "喚醒觀景窗" : "Always-On 黑屏"}
              </Button>

              <Button
                variant={camera.isBlackoutScreenLocked ? "secondary" : "outline"}
                size="sm"
                className={
                  camera.isBlackoutScreenLocked
                    ? "justify-start border-[var(--optic-amber)] text-[var(--optic-amber)]"
                    : "justify-start"
                }
                onClick={() =>
                  onSendCommand({
                    action: "controls",
                    blackoutScreenLocked: !camera.isBlackoutScreenLocked,
                  })
                }
              >
                <LockIcon data-icon="inline-start" />
                {camera.isBlackoutScreenLocked ? "解除暗屏鎖" : "鎖定暗屏"}
              </Button>

              <Button
                variant={camera.isFocusLocked ? "default" : "outline"}
                size="sm"
                className="justify-start"
                onClick={() =>
                  onSendCommand({
                    action: "controls",
                    lockFocus: !camera.isFocusLocked,
                  })
                }
              >
                <CrosshairIcon data-icon="inline-start" />
                {camera.isFocusLocked ? "焦距已鎖定" : "鎖定焦距"}
              </Button>

              <Button
                variant={camera.appleNativeGuardrailMode ? "default" : "outline"}
                size="sm"
                className="justify-start"
                onClick={() =>
                  onSendCommand({
                    action: "controls",
                    appleNativeGuardrailMode: !camera.appleNativeGuardrailMode,
                  })
                }
              >
                <ShieldIcon data-icon="inline-start" />
                原廠安全護欄
              </Button>

              <Button
                variant={camera.torchMode !== "off" ? "secondary" : "outline"}
                size="sm"
                className="justify-start"
                onClick={() =>
                  onSendCommand({ action: "controls", torchMode: nextTorch() })
                }
              >
                <FlashlightIcon data-icon="inline-start" />
                補光燈：{torchLabels[camera.torchMode] || "關"}
              </Button>

              <Button
                variant="outline"
                size="sm"
                className="justify-start"
                onClick={() =>
                  onSendCommand({
                    action: "controls",
                    mediaKind:
                      camera.mediaKind === "spatialPhoto"
                        ? "spatialVideo"
                        : "spatialPhoto",
                  })
                }
              >
                {camera.mediaKind === "spatialPhoto" ? (
                  <CameraIcon data-icon="inline-start" />
                ) : (
                  <VideoIcon data-icon="inline-start" />
                )}
                模式：{camera.mediaKind === "spatialPhoto" ? "照片" : "錄影"}
              </Button>
            </div>
          </TabsContent>

          {/* TAB 2: Blackmagic CINE & DockKit Gimbal */}
          <TabsContent value="cinema" className="mt-0 flex flex-col gap-4">
            <div className="grid grid-cols-2 gap-3">
              <Field>
                <FieldLabel>快門角度</FieldLabel>
                <Select
                  items={SHUTTER_ANGLES}
                  value={cinema.shutterAngle || "auto"}
                  onValueChange={(v) => {
                    if (v) onSendCommand({ action: "cinema", shutterAngle: v })
                  }}
                >
                  <SelectTrigger className="w-full">
                    <SelectValue />
                  </SelectTrigger>
                  <SelectContent>
                    <SelectGroup>
                      {SHUTTER_ANGLES.map((a) => (
                        <SelectItem key={a.value} value={a.value}>
                          {a.label}
                        </SelectItem>
                      ))}
                    </SelectGroup>
                  </SelectContent>
                </Select>
              </Field>

              <Field>
                <FieldLabel>白平衡</FieldLabel>
                <Select
                  items={WB_PRESETS}
                  value={cinema.whiteBalancePreset || "auto"}
                  onValueChange={(v) => {
                    if (v) onSendCommand({ action: "cinema", whiteBalancePreset: v })
                  }}
                >
                  <SelectTrigger className="w-full">
                    <SelectValue />
                  </SelectTrigger>
                  <SelectContent>
                    <SelectGroup>
                      {WB_PRESETS.map((w) => (
                        <SelectItem key={w.value} value={w.value}>
                          {w.label}
                        </SelectItem>
                      ))}
                    </SelectGroup>
                  </SelectContent>
                </Select>
              </Field>
            </div>

            <div className="grid grid-cols-2 gap-2">
              <Button
                variant={isLog ? "default" : "outline"}
                size="sm"
                className="justify-start"
                onClick={() =>
                  onSendCommand({
                    action: "cinema",
                    colorSpace: isLog ? "rec709" : "appleLog",
                  })
                }
              >
                <FilmIcon data-icon="inline-start" />
                Apple Log：{isLog ? "開" : "關"}
              </Button>

              <Button
                variant={camera.subjectTrackingEnabled ? "default" : "outline"}
                size="sm"
                className="justify-start"
                onClick={() =>
                  onSendCommand({
                    action: "track",
                    enabled: !camera.subjectTrackingEnabled,
                  })
                }
              >
                <EyeIcon data-icon="inline-start" />
                AI 追蹤：{camera.subjectTrackingEnabled ? "開" : "關"}
              </Button>
            </div>

            <Separator />

            {/* DockKit Gimbal D-Pad (mirrors WatchDockKitGimbalSheet!) */}
            <div className="flex flex-col items-center gap-2.5">
              <div className="flex w-full items-center justify-between text-xs">
                <span className="font-medium text-foreground">DockKit 雲台微調</span>
                <Badge variant={dockKit.isDocked || camera.isDocked ? "secondary" : "outline"}>
                  {dockKit.isDocked
                    ? dockKit.accessoryName || "DockKit 已連線"
                    : camera.isDocked
                      ? "DockKit 已連線"
                      : "未連接雲台"}
                </Badge>
              </div>

              <div className="grid grid-cols-3 gap-1.5">
                <div />
                <Button
                  variant="outline"
                  size="icon"
                  className="size-11"
                  onClick={() =>
                    onSendCommand({ action: "dockkit", gimbalAction: "tilt_up" })
                  }
                  aria-label="雲台上仰"
                >
                  <ArrowUpIcon />
                </Button>
                <div />
                <Button
                  variant="outline"
                  size="icon"
                  className="size-11"
                  onClick={() =>
                    onSendCommand({ action: "dockkit", gimbalAction: "pan_left" })
                  }
                  aria-label="雲台左轉"
                >
                  <ArrowLeftIcon />
                </Button>
                <Button
                  variant="secondary"
                  size="icon"
                  className="size-11"
                  onClick={() =>
                    onSendCommand({ action: "dockkit", gimbalAction: "recenter" })
                  }
                  aria-label="雲台回正"
                >
                  <CircleDotIcon />
                </Button>
                <Button
                  variant="outline"
                  size="icon"
                  className="size-11"
                  onClick={() =>
                    onSendCommand({ action: "dockkit", gimbalAction: "pan_right" })
                  }
                  aria-label="雲台右轉"
                >
                  <ArrowRightIcon />
                </Button>
                <div />
                <Button
                  variant="outline"
                  size="icon"
                  className="size-11"
                  onClick={() =>
                    onSendCommand({ action: "dockkit", gimbalAction: "tilt_down" })
                  }
                  aria-label="雲台下俯"
                >
                  <ArrowDownIcon />
                </Button>
                <div />
              </div>
            </div>
          </TabsContent>

          {/* TAB 3: In-App Settings Sync */}
          <TabsContent value="settings" className="mt-0 flex flex-col gap-3.5">
            <Field>
              <FieldLabel>iPhone App 介面語系</FieldLabel>
              <Select
                items={LANGUAGES}
                value={
                  LANGUAGES.some((l) => l.value === camera.language)
                    ? camera.language
                    : "zh-Hant"
                }
                onValueChange={(v) => {
                  if (v) onSendCommand({ action: "settings", language: v })
                }}
              >
                <SelectTrigger className="w-full">
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  <SelectGroup>
                    {LANGUAGES.map((l) => (
                      <SelectItem key={l.value} value={l.value}>
                        {l.label}
                      </SelectItem>
                    ))}
                  </SelectGroup>
                </SelectContent>
              </Select>
            </Field>

            <Separator />

            <div className="flex flex-col gap-3">
              {APP_SETTINGS_LIST.map((item) => {
                const checked = Boolean(camera[item.key])
                return (
                  <div
                    key={item.key}
                    className="flex items-center justify-between gap-3"
                  >
                    <div className="flex min-w-0 flex-col gap-0.5">
                      <span className="text-xs font-medium text-foreground">
                        {item.label}
                      </span>
                      <span className="text-[11px] text-muted-foreground">
                        {item.desc}
                      </span>
                    </div>
                    <Switch
                      checked={checked}
                      onCheckedChange={(next) =>
                        onSendCommand({ action: "settings", [item.key]: next })
                      }
                      aria-label={item.label}
                    />
                  </div>
                )
              })}
            </div>
          </TabsContent>

          {/* TAB 4: Live Command & Connection Log */}
          <TabsContent value="logs" className="mt-0 flex flex-col gap-2.5">
            <div className="flex items-center justify-between">
              <span className="text-xs text-muted-foreground">
                最近 {logs.length} 筆事件
              </span>
              <Button variant="ghost" size="xs" onClick={onClearLogs}>
                <Trash2Icon data-icon="inline-start" />
                清除
              </Button>
            </div>
            <ScrollArea className="h-64 rounded-lg border bg-muted/40 p-2.5">
              <div className="flex flex-col gap-1 font-mono text-[11px] leading-relaxed text-muted-foreground">
                {logs.length === 0 ? (
                  <span>尚無記錄。</span>
                ) : (
                  logs.map((line, i) => (
                    <div key={`${i}-${line.slice(0, 16)}`} className="break-words">
                      {line}
                    </div>
                  ))
                )}
              </div>
            </ScrollArea>
          </TabsContent>
        </CardContent>
      </Tabs>
    </Card>
  )
}
