/// The system authorizes and spawns the extension. Its start promise does not
/// need to finish before we can use the app-private, certificate-pinned channel.
/// A system refusal still fails immediately when it happens first.
Future<T> waitForOhosVpnStart<T>({required Future<T> ready, required Future<void> launch}) {
  return Future.any([ready, launch.then((_) => ready)]);
}
