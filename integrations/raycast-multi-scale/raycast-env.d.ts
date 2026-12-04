/// <reference types="@raycast/api">

/* 🚧 🚧 🚧
 * This file is auto-generated from the extension's manifest.
 * Do not modify manually. Instead, update the `package.json` file.
 * 🚧 🚧 🚧 */

/* eslint-disable @typescript-eslint/ban-types */

type ExtensionPreferences = {}

/** Preferences accessible in all the extension's commands */
declare type Preferences = ExtensionPreferences

declare namespace Preferences {
  /** Preferences accessible in the `set-zoom` command */
  export type SetZoom = ExtensionPreferences & {}
  /** Preferences accessible in the `zoom-in` command */
  export type ZoomIn = ExtensionPreferences & {}
  /** Preferences accessible in the `zoom-out` command */
  export type ZoomOut = ExtensionPreferences & {}
  /** Preferences accessible in the `reset-zoom` command */
  export type ResetZoom = ExtensionPreferences & {}
}

declare namespace Arguments {
  /** Arguments passed to the `set-zoom` command */
  export type SetZoom = {
  /** Percent */
  "percent": "100" | "110" | "125" | "150" | "175",
  /** App (blank: frontmost) */
  "app": string
}
  /** Arguments passed to the `zoom-in` command */
  export type ZoomIn = {
  /** App (blank: frontmost) */
  "app": string
}
  /** Arguments passed to the `zoom-out` command */
  export type ZoomOut = {
  /** App (blank: frontmost) */
  "app": string
}
  /** Arguments passed to the `reset-zoom` command */
  export type ResetZoom = {
  /** App (blank: frontmost) */
  "app": string
}
}

