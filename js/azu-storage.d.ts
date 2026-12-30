/**
 * The MD5 of a file in Base64, as `Azu::Storage.checksum`. Reads a chunk at a time, so a long file is never in memory.
 * @param {Blob} file
 * @param {number} [chunk] bytes to read at once, a multiple of 64
 * @returns {Promise<string>}
 */
export declare function checksum(file: Blob, chunk?: number): Promise<string>;
/** What went wrong with an upload. */
export declare class UploadError extends Error {
    status: number;
    body: string;
    /**
     * @param {string} message
     * @param {number} [status] of the answer that refused it; 0 without an answer
     * @param {string} [body] of that answer, when it came from your endpoint
     */
    constructor(message: string, status?: number, body?: string);
}
/**
 * Sends one file to the storage service and answers the signed id to attach it by.
 * @param {File} file
 * @param {{url: string, onProgress?: (loaded: number, total: number) => void, csrfToken?: string}} options `url` is your
 *   endpoint that calls `Azu::Storage.direct_upload!`; `csrfToken` is that of `csrf_metatag` unless you give one
 * @returns {Promise<string>} the signed id; rejects with an `UploadError`
 */
export declare function upload(file: File, { url, onProgress, csrfToken }: {
    url: string;
    onProgress?: (loaded: number, total: number) => void;
    csrfToken?: string;
}): Promise<string>;
