// Types of the browser global the script installs (window.AzuStorage), and of its events. Written by hand, as the shipped script is
// a classic IIFE; test/storage.test.mjs fails when it misses a member.
import type { UploadError, checksum, upload } from "./azu-storage";

export interface AzuStorage {
  upload: typeof upload;
  checksum: typeof checksum;
}

declare global {
  interface Window { AzuStorage: AzuStorage; }
  const AzuStorage: AzuStorage;

  interface DocumentEventMap {
    "azu-upload:start": CustomEvent<{ file: File }>;
    "azu-upload:progress": CustomEvent<{ file: File; loaded: number; total: number }>;
    "azu-upload:done": CustomEvent<{ file: File; signedId: string }>;
    /** `preventDefault()` when you tell the person yourself; else an alert does. */
    "azu-upload:error": CustomEvent<{ file: File; error: UploadError }>;
  }
}
