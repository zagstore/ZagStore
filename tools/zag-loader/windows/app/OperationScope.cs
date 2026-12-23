namespace ZagLoader;

/// What an operation may show and wait for. Apple ID work (sign-in, Sign Out,
/// Check App IDs, certificates) is not an installation: it never shows the
/// installation progress pill or Cancel installation, and it does not wait
/// for device discovery, which it does not use.
internal enum OperationScope { Installation, Device, Account }

internal static class OperationUi
{
    internal static bool ShowsInstallationProgress(OperationScope scope) => scope == OperationScope.Installation;

    internal static bool WaitsForDeviceDiscovery(OperationScope scope) => scope != OperationScope.Account;
}
