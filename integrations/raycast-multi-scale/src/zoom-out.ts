import { LaunchProps } from "@raycast/api";
import { zoom } from "./run-multi-scale";

export default async function command(props: LaunchProps<{ arguments: Arguments.ZoomOut }>) {
  await zoom(props.arguments.app, "out");
}
