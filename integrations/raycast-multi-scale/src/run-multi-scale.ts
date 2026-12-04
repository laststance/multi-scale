import { showHUD } from "@raycast/api";
import { execFile } from "node:child_process";

function runMultiScale(arguments_: string[]): Promise<{ stdout: string; stderr: string; code: number }> {
  return new Promise((resolve) => {
    execFile("multi-scale", arguments_, (error, stdout, stderr) => {
      const code = error ? (typeof error.code === "number" ? error.code : 1) : 0;
      resolve({ stdout, stderr, code });
    });
  });
}

function failureMessage(stdout: string, stderr: string): string {
  const jsonLine = stdout.trim().split("\n").find((line) => line.startsWith("{"));
  if (jsonLine) {
    try {
      const reply = JSON.parse(jsonLine) as { failure?: { what?: string; fix?: string } };
      if (reply.failure?.what) return reply.failure.fix ? `${reply.failure.what} ${reply.failure.fix}` : reply.failure.what;
    } catch {
      // Fall through to the text output.
    }
  }
  return stderr.trim() || stdout.trim() || "multi-scale did not answer";
}

export async function zoom(app: string | undefined, action: string): Promise<void> {
  const target = app?.trim() || "frontmost";
  const result = await runMultiScale(["zoom", target, action, "--json"]);
  if (result.code === 0) {
    await showHUD(action === "reset" ? `Reset ${target}` : `Zoomed ${target} to ${action}`);
  } else {
    await showHUD(`multi-scale: ${failureMessage(result.stdout, result.stderr)}`);
  }
}
