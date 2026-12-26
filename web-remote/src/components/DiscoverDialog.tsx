import * as React from "react"
import {
  CheckCircle2Icon,
  ChevronDownIcon,
  ExternalLinkIcon,
  KeyRoundIcon,
  PlusIcon,
  RadarIcon,
  ShieldCheckIcon,
  SquareIcon,
  WifiIcon,
  ZapIcon,
} from "lucide-react"

import { Alert, AlertDescription } from "@/components/ui/alert"
import { Badge } from "@/components/ui/badge"
import { Button } from "@/components/ui/button"
import {
  Collapsible,
  CollapsibleContent,
  CollapsibleTrigger,
} from "@/components/ui/collapsible"
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog"
import { Input } from "@/components/ui/input"
import { Label } from "@/components/ui/label"
import { Progress } from "@/components/ui/progress"
import { ScrollArea } from "@/components/ui/scroll-area"
import { Switch } from "@/components/ui/switch"
import {
  type DiscoveredDevice,
  detectLocalSubnetViaWebRTC,
  getRememberedDevices,
  isLocalhostWebapp,
  normalizeBaseUrl,
  probeCameraDuoDevice,
  rememberDiscoveredDevice,
} from "@/lib/cameraApi"

interface DiscoverDialogProps {
  open: boolean
  onOpenChange: (open: boolean) => void
  currentEndpoint: string
  optionalToken: string
  onOptionalTokenChange: (val: string) => void
  onSelectDevice: (device: DiscoveredDevice) => Promise<void>
}

const SUBNET_PRESETS = [
  "192.168.86",
  "192.168.1",
  "192.168.0",
  "192.168.50",
  "10.0.0",
  "172.20.10",
]

export function DiscoverDialog({
  open,
  onOpenChange,
  currentEndpoint,
  optionalToken,
  onOptionalTokenChange,
  onSelectDevice,
}: DiscoverDialogProps) {
  const [subnet, setSubnet] = React.useState("192.168.86")
  const [scanSubnet, setScanSubnet] = React.useState(true)
  const [scanning, setScanning] = React.useState(false)
  const [progress, setProgress] = React.useState(0)
  const [statusText, setStatusText] = React.useState("尚未開始掃描。")
  const [lnaBadge, setLnaBadge] = React.useState("待請求區域網路權限")
  const [devices, setDevices] = React.useState<DiscoveredDevice[]>([])
  const [customHost, setCustomHost] = React.useState("")
  const [tokenOpen, setTokenOpen] = React.useState(false)
  const abortRef = React.useRef<AbortController | null>(null)

  const refreshPermissionBadge = React.useCallback(async () => {
    try {
      if (navigator.permissions?.query) {
        const res = await navigator.permissions.query({
          name: "local-network-access" as PermissionName,
        })
        const map: Record<string, string> = {
          granted: "區域網路權限：已授權",
          prompt: "點擊掃描以請求授權",
          denied: "區域網路權限已拒絕（請至瀏覽器網站設定開啟）",
        }
        setLnaBadge(map[res.state] || `權限：${res.state}`)
        return
      }
    } catch {}
    setLnaBadge("點擊掃描觸發系統區域網路詢問")
  }, [])

  React.useEffect(() => {
    if (!open) {
      abortRef.current?.abort()
      setScanning(false)
      return
    }
    const hostMatch = window.location.hostname.match(
      /^(\d{1,3}\.\d{1,3}\.\d{1,3})\.\d{1,3}$/
    )
    if (hostMatch) {
      setSubnet(hostMatch[1])
    } else {
      try {
        const saved = localStorage.getItem("cameraduo.remote.lastSubnet")
        if (saved) setSubnet(saved)
      } catch {}
      detectLocalSubnetViaWebRTC().then((sub) => {
        if (sub) {
          setSubnet(sub)
          try {
            localStorage.setItem("cameraduo.remote.lastSubnet", sub)
          } catch {}
        }
      })
    }
    refreshPermissionBadge()
    setDevices(getRememberedDevices().map((d) => ({ ...d, online: false })))
  }, [open, refreshPermissionBadge])

  const stopScan = () => {
    abortRef.current?.abort()
    abortRef.current = null
    setScanning(false)
  }

  const startScan = async () => {
    stopScan()
    const ctrl = new AbortController()
    abortRef.current = ctrl
    setScanning(true)
    setProgress(5)
    setStatusText("正在請求區域網路權限並掃描本機與區網內 Camera Duo（Port 8790）…")

    const candidates = new Set<string>([
      "http://127.0.0.1:8790",
      "http://localhost:8790",
      "http://iphone.local:8790",
      "http://iPhone.local:8790",
    ])
    const typed = normalizeBaseUrl(currentEndpoint)
    if (typed) candidates.add(typed)
    for (const d of getRememberedDevices()) {
      if (d.url) candidates.add(normalizeBaseUrl(d.url))
    }
    if (window.location.port === "8790" || window.location.port === "8791") {
      candidates.add(window.location.origin)
    }

    if (scanSubnet) {
      const prefix = subnet.trim().replace(/\.+$/, "")
      if (/^\d{1,3}\.\d{1,3}\.\d{1,3}$/.test(prefix)) {
        try {
          localStorage.setItem("cameraduo.remote.lastSubnet", prefix)
        } catch {}
        for (let i = 1; i <= 254; i++) {
          candidates.add(`http://${prefix}.${i}:8790`)
        }
      }
    }

    const list = Array.from(candidates)
    const foundMap = new Map<string, DiscoveredDevice>()
    const batchSize = 32
    let done = 0
    let blockedCount = 0

    for (let i = 0; i < list.length; i += batchSize) {
      if (ctrl.signal.aborted) break
      const batch = list.slice(i, i + batchSize)
      const results = await Promise.all(
        batch.map((u) => probeCameraDuoDevice(u, ctrl.signal))
      )
      for (const r of results) {
        if (!r) continue
        if ("blockedMixedContent" in r) {
          blockedCount += 1
        } else if (r.online) {
          foundMap.set(r.url, r)
          rememberDiscoveredDevice(r)
        }
      }
      done += batch.length
      setProgress(Math.min(100, Math.round((done / list.length) * 100)))
      setStatusText(`掃描進度 ${done}/${list.length} · 已找到 ${foundMap.size} 台裝置`)
      setDevices(Array.from(foundMap.values()))
    }

    await refreshPermissionBadge()
    if (!ctrl.signal.aborted) {
      if (foundMap.size > 0) {
        setStatusText(
          `搜尋完成：共發現 ${foundMap.size} 台 Camera Duo 裝置。`
        )
      } else if (blockedCount > 20) {
        setStatusText(
          "目前瀏覽器在 HTTPS 頁面阻擋了區網 HTTP 掃描（Mixed Content）。可改用 Chrome 並允許區域網路，或直接開啟 iPhone 本機 https://<iPhone-IP>:8791/app 或 http://<iPhone-IP>:8790/app。"
        )
      } else {
        setStatusText(
          "搜尋完成：未發現線上的 Camera Duo。請確認 iPhone 已解鎖開啟 App 並與本機在同一 Wi-Fi 子網。"
        )
      }
    }
    setScanning(false)
  }

  const handleProbeCustom = async (e: React.FormEvent) => {
    e.preventDefault()
    const trimmed = customHost.trim()
    if (!trimmed) return
    const base = normalizeBaseUrl(
      trimmed.includes(":") ? trimmed : `${trimmed}:8790`
    )
    setStatusText(`正在探測 ${base} …`)
    const res = await probeCameraDuoDevice(base)
    if (res && !("blockedMixedContent" in res) && res.online) {
      rememberDiscoveredDevice(res)
      setDevices((prev) => [res, ...prev.filter((d) => d.url !== res.url)])
      setStatusText(`找到裝置：${res.url}`)
      setCustomHost("")
    } else {
      setStatusText(`無法連線 ${base}，請確認 iPhone 已開啟 Camera Duo 且在同一區網。`)
    }
  }

  const isLocal = isLocalhostWebapp()

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="sm:max-w-lg">
        <DialogHeader>
          <DialogTitle className="flex items-center gap-2">
            <RadarIcon className="size-4 text-primary" />
            授權並搜尋附近 Camera Duo 裝置
          </DialogTitle>
          <DialogDescription>
            保留 HTTP :8790 進行區網裝置探索，並同步支援 Self-Signed HTTPS :8791。
            一般無需輸入 Token，由 iPhone 授權彈窗即可控制（localhost 網頁自動免授權）。
          </DialogDescription>
        </DialogHeader>

        <div className="flex flex-col gap-3">
          {/* Subnet & Permission Row */}
          <div className="flex flex-wrap items-center justify-between gap-2">
            <Badge variant="secondary" className="gap-1.5 font-normal">
              <WifiIcon className="size-3" />
              {lnaBadge}
            </Badge>
            <div className="flex items-center gap-2">
              <Label htmlFor="subnet-sweep" className="text-xs text-muted-foreground">
                掃描 .1–.254
              </Label>
              <Switch
                id="subnet-sweep"
                size="sm"
                checked={scanSubnet}
                onCheckedChange={setScanSubnet}
              />
            </div>
          </div>

          <div className="flex flex-wrap items-center gap-2">
            <Input
              value={subnet}
              onChange={(e) => setSubnet(e.target.value)}
              className="w-32 font-mono text-xs"
              placeholder="192.168.86"
              aria-label="區網子網前綴"
            />
            <div className="flex flex-wrap gap-1">
              {SUBNET_PRESETS.map((preset) => (
                <Button
                  key={preset}
                  type="button"
                  variant={subnet === preset ? "secondary" : "outline"}
                  size="xs"
                  className="font-mono"
                  onClick={() => {
                    setSubnet(preset)
                    setScanSubnet(true)
                  }}
                >
                  {preset}
                </Button>
              ))}
            </div>
          </div>

          {/* Scan Actions */}
          <div className="flex flex-wrap items-center gap-2">
            <Button
              type="button"
              onClick={startScan}
              disabled={scanning}
            >
              <RadarIcon data-icon="inline-start" />
              {scanning ? "掃描中…" : "授權並開始搜尋"}
            </Button>
            <Button
              type="button"
              variant="outline"
              onClick={stopScan}
              disabled={!scanning}
            >
              <SquareIcon data-icon="inline-start" />
              停止
            </Button>
          </div>

          {/* Progress */}
          <div className="flex flex-col gap-1.5">
            <Progress value={progress} />
            <p className="text-xs text-muted-foreground">{statusText}</p>
          </div>

          {/* Discovered Device List */}
          <ScrollArea className="max-h-52 rounded-lg border bg-muted/30 p-2">
            {devices.length === 0 ? (
              <div className="p-3 text-center text-xs text-muted-foreground">
                尚無已探索裝置。請確認 iPhone 已開啟 Camera Duo（HTTP :8790 / HTTPS :8791），再按「授權並開始搜尋」。
              </div>
            ) : (
              <div className="flex flex-col gap-2">
                {devices.map((dev) => {
                  const skipPrompt = isLocal || Boolean(dev.localhostBypass)
                  let httpsUrl: string | null = null
                  if (dev.online && dev.httpsPort) {
                    try {
                      const u = new URL(dev.url)
                      httpsUrl = `https://${u.hostname}:${dev.httpsPort}/app`
                    } catch {}
                  }
                  return (
                    <div
                      key={dev.url}
                      className="flex flex-wrap items-center justify-between gap-2 rounded-lg border bg-card p-2.5"
                    >
                      <div className="flex min-w-0 flex-col gap-0.5">
                        <div className="flex items-center gap-1.5 text-xs font-semibold">
                          <CheckCircle2Icon
                            className={
                              dev.online
                                ? "size-3.5 text-[var(--optic-green)]"
                                : "size-3.5 text-muted-foreground"
                            }
                          />
                          <span className="truncate">
                            {dev.label || "Camera Duo"}
                            {dev.profile ? ` · ${dev.profile}` : ""}
                          </span>
                        </div>
                        <div className="flex flex-wrap items-center gap-1.5 text-[11px] text-muted-foreground">
                          <span className="font-mono">{dev.url}</span>
                          {dev.orientation && <span>· {dev.orientation}</span>}
                          {dev.battery && <span className="tabular-nums">· {dev.battery}</span>}
                          {dev.online && (
                            <span className="inline-flex items-center gap-0.5 text-primary">
                              {skipPrompt ? (
                                <>
                                  <ZapIcon className="size-3" />
                                  Localhost 免授權
                                </>
                              ) : dev.writeUnlocked ? (
                                <>
                                  <ShieldCheckIcon className="size-3" />
                                  已授權
                                </>
                              ) : (
                                "由 iPhone 授權"
                              )}
                            </span>
                          )}
                        </div>
                      </div>

                      <div className="flex items-center gap-1.5">
                        {httpsUrl && (
                          <Button
                            variant="outline"
                            size="xs"
                            nativeButton={false}
                            render={
                              <a
                                href={httpsUrl}
                                target="_blank"
                                rel="noopener noreferrer"
                              />
                            }
                          >
                            HTTPS :{dev.httpsPort}
                            <ExternalLinkIcon data-icon="inline-end" />
                          </Button>
                        )}
                        <Button
                          size="xs"
                          variant={dev.online ? "default" : "secondary"}
                          onClick={async () => {
                            stopScan()
                            onOpenChange(false)
                            await onSelectDevice(dev)
                          }}
                        >
                          {dev.online && !dev.writeUnlocked && !skipPrompt
                            ? "連線並授權"
                            : "連線"}
                        </Button>
                      </div>
                    </div>
                  )
                })}
              </div>
            )}
          </ScrollArea>

          {/* Direct Host/IP Probe */}
          <form onSubmit={handleProbeCustom} className="flex items-center gap-2">
            <Input
              value={customHost}
              onChange={(e) => setCustomHost(e.target.value)}
              placeholder="手動探測 IP / Host（例：192.168.86.141）"
              className="flex-1 font-mono text-xs"
            />
            <Button type="submit" variant="outline" size="sm">
              <PlusIcon data-icon="inline-start" />
              探測
            </Button>
          </form>

          {/* Optional Advanced Bearer Token (Memory-only, collapsed by default) */}
          <Collapsible open={tokenOpen} onOpenChange={setTokenOpen}>
            <CollapsibleTrigger
              render={
                <Button
                  type="button"
                  variant="ghost"
                  size="xs"
                  className="w-full justify-between text-muted-foreground"
                />
              }
            >
              <span className="inline-flex items-center gap-1.5">
                <KeyRoundIcon className="size-3" />
                進階：選填 Bearer Token（一般免填，僅存記憶體）
              </span>
              <ChevronDownIcon className="size-3.5" />
            </CollapsibleTrigger>
            <CollapsibleContent className="pt-2">
              <Input
                type="password"
                value={optionalToken}
                onChange={(e) => onOptionalTokenChange(e.target.value)}
                placeholder="選填 Bearer Token（不會寫入 localStorage）"
                className="font-mono text-xs"
                aria-label="Optional Bearer Token"
              />
            </CollapsibleContent>
          </Collapsible>

          {window.location.protocol === "https:" && (
            <Alert>
              <AlertDescription className="text-xs">
                iPhone 同時開啟 <strong>HTTP :8790</strong>（供區網探索）與{" "}
                <strong>Self-Signed HTTPS :8791</strong>。若在 HTTPS（GitHub Pages）下區網
                HTTP 被瀏覽器攔截，可直接開啟{" "}
                <code className="font-mono">https://&lt;iPhone-IP&gt;:8791/app</code>{" "}
                或 <code className="font-mono">http://&lt;iPhone-IP&gt;:8790/app</code>。
              </AlertDescription>
            </Alert>
          )}
        </div>
      </DialogContent>
    </Dialog>
  )
}
