#!/usr/bin/env node
/**
 * Updates docs/source.json (AltStore / SideStore compatible repository feed)
 * whenever a new Camera Duo release IPA is built or tagged.
 *
 * Usage:
 *   node scripts/update-source-json.mjs \
 *     --version 1.1.1 \
 *     --build 3 \
 *     --download-url https://github.com/yongjhih/camera-duo/releases/download/v1.1.1/CameraDuo.ipa \
 *     --size 553950 \
 *     --sha256 b46e4e28... \
 *     --description "Release notes..."
 */
import fs from 'node:fs';
import path from 'node:path';

function parseArgs(argv) {
  const out = {};
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg.startsWith('--')) {
      const key = arg.slice(2);
      const val = argv[i + 1] && !argv[i + 1].startsWith('--') ? argv[++i] : 'true';
      out[key] = val;
    }
  }
  return out;
}

const args = parseArgs(process.argv.slice(2));
const sourcePath = path.resolve(args.file || 'docs/source.json');
const version = (args.version || '1.1.1').replace(/^v/, '');
const buildVersion = String(args.build || version.split('.').reduce((acc, n) => acc * 100 + Number(n || 0), 0));
const date = args.date || new Date().toISOString().slice(0, 10);
const downloadURL = args['download-url'] || `https://github.com/yongjhih/camera-duo/releases/download/v${version}/CameraDuo.ipa`;
const size = Number(args.size || 0);
const sha256 = args.sha256 || '';
const description = args.description || `Camera Duo v${version}: 4K 30fps / 1080p 60fps 10-bit HLG HDR Spatial Video studio with Metal stereo rectification, Apple DockKit (Flow 3 Pro NFC), in-app AI Chat Copilot, and MCP Service.`;

const baseSource = fs.existsSync(sourcePath)
  ? JSON.parse(fs.readFileSync(sourcePath, 'utf8'))
  : {
      name: 'Camera Duo Official Source',
      identifier: 'com.github.yongjhih.cameraduo.source',
      subtitle: 'Open-Source 4K HDR Spatial Video Studio for Apple Vision Pro',
      description: 'Install and auto-update Camera Duo via SideStore or AltStore. Features Route B 4K 30fps / 1080p 60fps 10-bit HLG MV-HEVC capture, Apple DockKit (Insta360 Flow 3 Pro NFC), built-in 3D viewer, AI Chat Copilot, and In-App MCP Service.',
      iconURL: 'https://yongjhih.github.io/camera-duo/assets/icon.png',
      website: 'https://yongjhih.github.io/camera-duo/',
      sourceURL: 'https://yongjhih.github.io/camera-duo/source.json',
      tintColor: '#08738A',
      featuredApps: ['com.github.yongjhih.cameraduo'],
      apps: [],
      news: []
    };

const existingApp = baseSource.apps?.[0] || {
  name: 'Camera Duo',
  bundleIdentifier: 'com.github.yongjhih.cameraduo',
  developerName: 'yongjhih',
  subtitle: '4K HDR Spatial Video Studio + DockKit + AI MCP',
  localizedDescription: 'Open-source SwiftUI spatial video studio for iPhone 15 Pro / 16 Pro and Apple Vision Pro.\n\n• Route B Dual-Camera Pipeline: 4K 30fps & 1080p 60fps 10-bit HLG HDR MV-HEVC with Metal optical rectification\n• Route A Official iOS 18+ Spatial API support\n• Apple DockKit NFC Gimbal support (Insta360 Flow 3 Pro shutter, subject tracking, stereo-safe speed limits)\n• Built-in On-Device 3D Viewer (Parallel, Cross-Eyed, Anaglyph, Wigglegram, Cardboard) & Batch SBS / Over-Under MP4 Export\n• Built-in AI Chat Copilot & Live In-App MCP Service (/mcp & /mcp.html)',
  iconURL: 'https://yongjhih.github.io/camera-duo/assets/icon.png',
  tintColor: '#08738A',
  category: 'photo-video',
  screenshotURLs: [
    'https://yongjhih.github.io/camera-duo/assets/app-capture-dark.webp',
    'https://yongjhih.github.io/camera-duo/assets/app-capture-tools.webp',
    'https://yongjhih.github.io/camera-duo/assets/app-ai-chat.webp',
    'https://yongjhih.github.io/camera-duo/assets/app-3d-viewer.webp',
    'https://yongjhih.github.io/camera-duo/assets/app-library-light.webp',
    'https://yongjhih.github.io/camera-duo/assets/app-optics-dark.webp'
  ],
  appPermissions: {
    entitlements: [],
    privacy: {
      NSCameraUsageDescription: 'Camera Duo uses the Wide and Ultra-Wide cameras simultaneously to record 4K / 60fps HDR Spatial Videos for Apple Vision Pro.',
      NSMicrophoneUsageDescription: 'Camera Duo records stereo audio alongside Spatial Video clips.',
      NSLocalNetworkUsageDescription: 'Camera Duo runs an optional local MCP Service and MCP Page so your Mac or AI assistant on the same Wi-Fi network can inspect and control spatial video capture.',
      NSPhotoLibraryAddUsageDescription: 'Camera Duo saves recorded MV-HEVC Spatial Videos directly to Photos so they sync to Apple Vision Pro via iCloud.',
      NSPhotoLibraryUsageDescription: 'Camera Duo reads saved Spatial Videos to convert them to Side-by-Side or Over-Under 3D formats.'
    }
  },
  versions: []
};

const newVersionEntry = {
  version,
  buildVersion,
  date,
  localizedDescription: description,
  downloadURL,
  size,
  minOSVersion: '17.4',
  ...(sha256 ? { sha256 } : {})
};

const filteredVersions = (existingApp.versions || []).filter((v) => v.version !== version);
existingApp.versions = [newVersionEntry, ...filteredVersions];

// Top-level fields strictly required by SideStore alongside versions[]
existingApp.version = version;
existingApp.versionDate = date;
existingApp.versionDescription = description;
existingApp.downloadURL = downloadURL;
existingApp.size = size;

baseSource.apps = [existingApp];
baseSource.news = [
  {
    title: `Camera Duo v${version} Released`,
    identifier: `cameraduo-v${version}`,
    caption: description,
    date,
    tintColor: '#08738A',
    imageURL: 'https://yongjhih.github.io/camera-duo/assets/app-capture-tools.webp',
    appID: 'com.github.yongjhih.cameraduo',
    notify: true
  },
  ...(baseSource.news || []).filter((n) => n.identifier !== `cameraduo-v${version}`).slice(0, 4)
];

fs.mkdirSync(path.dirname(sourcePath), { recursive: true });
fs.writeFileSync(sourcePath, JSON.stringify(baseSource, null, 2) + '\n', 'utf8');
console.log(`Updated ${sourcePath} with Camera Duo v${version} (${size} bytes)`);
