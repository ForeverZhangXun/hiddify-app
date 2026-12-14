export const start: (base: string, work: string, temp: string, client: string, port: number) => Promise<string>;
export const stop: () => Promise<string>;
export const certificate: () => string;
export const takeTunRequest: () => string;
export const answerTun: (id: number, fd: number) => boolean;
export const failed: () => boolean;
