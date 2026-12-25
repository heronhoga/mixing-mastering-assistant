/**
 * Native desktop bridge backed by Tauri v2 (Rust + WKWebView).
 * Gracefully falls back when previewed in a standard web browser.
 */

import { invoke, isTauri } from '@tauri-apps/api/core';
import { getCurrentWebview } from '@tauri-apps/api/webview';
import { open as openDialog, save as saveDialog } from '@tauri-apps/plugin-dialog';

export function isDesktopApp(): boolean {
  try {
    return isTauri();
  } catch {
    return false;
  }
}

export async function openAudioFileDialog(title = 'Select Audio Track'): Promise<string | null> {
  if (!isDesktopApp()) return null;
  const selected = await openDialog({
    title,
    multiple: false,
    directory: false,
    filters: [
      {
        name: 'Audio Files',
        extensions: ['wav', 'wave', 'flac', 'mp3', 'm4a', 'aac', 'aif', 'aiff', 'ogg', 'caf'],
      },
    ],
  });
  if (typeof selected === 'string') return selected;
  return null;
}

export async function saveAudioFileDialog(defaultName: string, ext: string): Promise<string | null> {
  if (!isDesktopApp()) return null;
  const selected = await saveDialog({
    title: 'Export Mastered Audio',
    defaultPath: defaultName,
    filters: [
      {
        name: `${ext.toUpperCase()} Audio`,
        extensions: [ext],
      },
    ],
  });
  return typeof selected === 'string' ? selected : null;
}

export async function revealInFolder(filePath: string): Promise<void> {
  if (!isDesktopApp()) return;
  await invoke('reveal_in_folder', { path: filePath });
}

export type NativeDropHandler = (paths: string[], position: { x: number; y: number }) => void;

export async function listenNativeFileDrop(onDrop: NativeDropHandler): Promise<() => void> {
  if (!isDesktopApp()) return () => {};
  const unlisten = await getCurrentWebview().onDragDropEvent((event) => {
    if (event.payload.type === 'drop') {
      const { paths, position } = event.payload;
      if (paths.length > 0) {
        onDrop(paths, { x: position.x, y: position.y });
      }
    }
  });
  return unlisten;
}
