import { LaunchProps } from "@raycast/api";
import { zoom } from "./run-multi-scale";

export default async function command(props: LaunchProps<{ arguments: Arguments.SetZoom }>) {
  await zoom(props.arguments.app, props.arguments.percent);
}
