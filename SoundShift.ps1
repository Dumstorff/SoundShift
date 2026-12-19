# Automatically use the wireless headset when Windows reports its playback
# endpoint as active, then return to the speaker endpoint after a grace period.

if ($SoundShiftReleaseConfig) {
    $releaseConfig = $SoundShiftReleaseConfig | ConvertFrom-Json
} else {
    $releaseConfig = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'SoundShift.Release.json') -Raw | ConvertFrom-Json
}
$appVersion = [version]$releaseConfig.Version
$releaseRepository = [string]$releaseConfig.Repository

$HeadphoneName = ''
$SpeakerName = ''
$GracePeriodSeconds = 20
$PollIntervalMilliseconds = 1000

if (-not ('SoundShift.Audio' -as [type])) {
    try {
    Add-Type -ErrorAction Stop -Language CSharp -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices;

namespace SoundShift {
    public enum Role { Console = 0, Multimedia = 1, Communications = 2 }

    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDeviceEnumerator {
        [PreserveSig] int EnumAudioEndpoints(int dataFlow, int stateMask, out IMMDeviceCollection devices);
        [PreserveSig] int GetDefaultAudioEndpoint(int dataFlow, Role role, out IMMDevice device);
        [PreserveSig] int GetDevice([MarshalAs(UnmanagedType.LPWStr)] string id, out IMMDevice device);
        [PreserveSig] int RegisterEndpointNotificationCallback(IntPtr callback);
        [PreserveSig] int UnregisterEndpointNotificationCallback(IntPtr callback);
    }

    [ComImport, Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDeviceCollection {
        [PreserveSig] int GetCount(out uint count);
        [PreserveSig] int Item(uint index, out IMMDevice device);
    }

    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDevice {
        [PreserveSig] int Activate(ref Guid iid, int clsctx, IntPtr activationParams, out IntPtr instance);
        [PreserveSig] int OpenPropertyStore(int access, out IPropertyStore store);
        [PreserveSig] int GetId([MarshalAs(UnmanagedType.LPWStr)] out string id);
        [PreserveSig] int GetState(out int state);
    }

    [StructLayout(LayoutKind.Sequential)]
    struct PropertyKey { public Guid formatId; public int propertyId; }

    [StructLayout(LayoutKind.Sequential)]
    struct PropVariant {
        public ushort vt, reserved1, reserved2, reserved3;
        public IntPtr pointerValue;
        public IntPtr extraValue;
    }

    [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPropertyStore {
        [PreserveSig] int GetCount(out uint count);
        [PreserveSig] int GetAt(uint index, out PropertyKey key);
        [PreserveSig] int GetValue(ref PropertyKey key, out PropVariant value);
        [PreserveSig] int SetValue(ref PropertyKey key, ref PropVariant value);
        [PreserveSig] int Commit();
    }

    [ComImport, Guid("5CDF2C82-841E-4546-9722-0CF74078229A"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioEndpointVolume {
        [PreserveSig] int RegisterControlChangeNotify(IntPtr notify);
        [PreserveSig] int UnregisterControlChangeNotify(IntPtr notify);
        [PreserveSig] int GetChannelCount(out uint count);
        [PreserveSig] int SetMasterVolumeLevel(float level, ref Guid context);
        [PreserveSig] int SetMasterVolumeLevelScalar(float level, ref Guid context);
        [PreserveSig] int GetMasterVolumeLevel(out float level);
        [PreserveSig] int GetMasterVolumeLevelScalar(out float level);
    }

    [ComImport, Guid("F8679F50-850A-41CF-9C72-430F290290C8"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPolicyConfig {
        [PreserveSig] int GetMixFormat([MarshalAs(UnmanagedType.LPWStr)] string id, out IntPtr format);
        [PreserveSig] int GetDeviceFormat([MarshalAs(UnmanagedType.LPWStr)] string id, int defaultFormat, out IntPtr format);
        [PreserveSig] int ResetDeviceFormat([MarshalAs(UnmanagedType.LPWStr)] string id);
        [PreserveSig] int SetDeviceFormat([MarshalAs(UnmanagedType.LPWStr)] string id, IntPtr format, IntPtr mixFormat);
        [PreserveSig] int GetProcessingPeriod([MarshalAs(UnmanagedType.LPWStr)] string id, out long defaultPeriod, out long minimumPeriod);
        [PreserveSig] int SetProcessingPeriod([MarshalAs(UnmanagedType.LPWStr)] string id, IntPtr period);
        [PreserveSig] int GetShareMode([MarshalAs(UnmanagedType.LPWStr)] string id, IntPtr mode);
        [PreserveSig] int SetShareMode([MarshalAs(UnmanagedType.LPWStr)] string id, IntPtr mode);
        [PreserveSig] int GetPropertyValue([MarshalAs(UnmanagedType.LPWStr)] string id, ref PropertyKey key, IntPtr value);
        [PreserveSig] int SetPropertyValue([MarshalAs(UnmanagedType.LPWStr)] string id, ref PropertyKey key, IntPtr value);
        [PreserveSig] int SetDefaultEndpoint([MarshalAs(UnmanagedType.LPWStr)] string id, Role role);
        [PreserveSig] int SetEndpointVisibility([MarshalAs(UnmanagedType.LPWStr)] string id, int visible);
    }

    [ComImport, Guid("870AF99C-171D-4F9E-AF0D-E63DF40C2BC9")]
    class PolicyConfigClient { }

    public sealed class Endpoint {
        public string Id { get; set; }
        public string Name { get; set; }
        public int State { get; set; }
        public override string ToString() { return Name ?? ""; }
    }

    public static class Audio {
        // CLSID_MMDeviceEnumerator; A95664D2... is the interface IID, not the activation CLSID.
        static readonly Guid EnumeratorId = new Guid("BCDE0395-E52F-467C-8E3D-C4579291692E");
        static readonly PropertyKey FriendlyName = new PropertyKey {
            formatId = new Guid("A45C254E-DF1C-4EFD-8020-67D146A850E0"), propertyId = 14
        };
        [DllImport("ole32.dll")] static extern int PropVariantClear(ref PropVariant value);

        static IMMDeviceEnumerator Enumerator() {
            return (IMMDeviceEnumerator)Activator.CreateInstance(Type.GetTypeFromCLSID(EnumeratorId));
        }

        static Endpoint Read(IMMDevice device) {
            var endpoint = new Endpoint();
            string id;
            int state;
            Marshal.ThrowExceptionForHR(device.GetId(out id));
            Marshal.ThrowExceptionForHR(device.GetState(out state));
            endpoint.Id = id;
            endpoint.State = state;
            IPropertyStore store;
            Marshal.ThrowExceptionForHR(device.OpenPropertyStore(0, out store));
            PropVariant value;
            PropertyKey key = FriendlyName;
            Marshal.ThrowExceptionForHR(store.GetValue(ref key, out value));
            try { endpoint.Name = value.vt == 31 ? Marshal.PtrToStringUni(value.pointerValue) : ""; }
            finally { PropVariantClear(ref value); Marshal.ReleaseComObject(store); }
            return endpoint;
        }

        public static Endpoint[] GetRenderEndpoints() {
            IMMDeviceCollection devices;
            // The switcher only needs currently usable render endpoints. Scanning
            // stale unplugged/nonpresent devices can fail on some audio drivers.
            Marshal.ThrowExceptionForHR(Enumerator().EnumAudioEndpoints(0, 0x1, out devices));
            uint count;
            Marshal.ThrowExceptionForHR(devices.GetCount(out count));
            var results = new Endpoint[count];
            for (uint i = 0; i < count; i++) {
                IMMDevice device;
                Marshal.ThrowExceptionForHR(devices.Item(i, out device));
                results[i] = Read(device);
                Marshal.ReleaseComObject(device);
            }
            Marshal.ReleaseComObject(devices);
            return results;
        }

        public static Endpoint GetDefault() {
            IMMDevice device;
            Marshal.ThrowExceptionForHR(Enumerator().GetDefaultAudioEndpoint(0, Role.Multimedia, out device));
            Endpoint result = Read(device);
            Marshal.ReleaseComObject(device);
            return result;
        }

        public static void SetDefault(string id) {
            IPolicyConfig policy = (IPolicyConfig)new PolicyConfigClient();
            foreach (Role role in Enum.GetValues(typeof(Role))) {
                int hr = policy.SetDefaultEndpoint(id, role);
                Marshal.ThrowExceptionForHR(hr);
            }
            Marshal.ReleaseComObject(policy);
        }

        public static void SetVolume(string id, int percent) {
            IMMDevice device;
            Marshal.ThrowExceptionForHR(Enumerator().GetDevice(id, out device));
            try {
                Guid iid = new Guid("5CDF2C82-841E-4546-9722-0CF74078229A");
                IntPtr pointer;
                Marshal.ThrowExceptionForHR(device.Activate(ref iid, 23, IntPtr.Zero, out pointer));
                object volumeObject = Marshal.GetObjectForIUnknown(pointer);
                try {
                    IAudioEndpointVolume volume = (IAudioEndpointVolume)volumeObject;
                    Guid context = Guid.Empty;
                    Marshal.ThrowExceptionForHR(volume.SetMasterVolumeLevelScalar(Math.Max(0, Math.Min(100, percent)) / 100.0f, ref context));
                    Marshal.ReleaseComObject(volume);
                } finally { Marshal.Release(pointer); }
            } finally { Marshal.ReleaseComObject(device); }
        }
    }

    // The Arctis Pro Wireless transmitter stays present as a USB audio device
    // even when the headset is off. Its HID status reply is the reliable signal.
    public static class HeadsetHid {
        const uint DigcfPresent = 0x2, DigcfDeviceInterface = 0x10;
        const uint GenericRead = 0x80000000, GenericWrite = 0x40000000;
        const uint ShareRead = 1, ShareWrite = 2, OpenExisting = 3, FileFlagOverlapped = 0x40000000;
        const uint ErrorIoPending = 997, WaitObject0 = 0, WaitTimeout = 258;
        static string lastDiagnostic = "Not checked";
        public static string LastDiagnostic { get { return lastDiagnostic; } }

        [StructLayout(LayoutKind.Sequential)] struct InterfaceData {
            public int Size; public Guid InterfaceClassGuid; public int Flags; public IntPtr Reserved;
        }
        [StructLayout(LayoutKind.Sequential)] struct HidCaps {
            public ushort Usage, UsagePage, InputReportByteLength, OutputReportByteLength, FeatureReportByteLength;
            [MarshalAs(UnmanagedType.ByValArray, SizeConst = 17)] public ushort[] Reserved;
            public ushort NumberLinkCollectionNodes, NumberInputButtonCaps, NumberInputValueCaps,
                NumberInputDataIndices, NumberOutputButtonCaps, NumberOutputValueCaps,
                NumberOutputDataIndices, NumberFeatureButtonCaps, NumberFeatureValueCaps,
                NumberFeatureDataIndices;
        }
        [StructLayout(LayoutKind.Sequential)] struct Overlapped {
            public IntPtr Internal, InternalHigh; public uint Offset, OffsetHigh; public IntPtr Event;
        }

        [DllImport("hid.dll")] static extern void HidD_GetHidGuid(out Guid guid);
        [DllImport("hid.dll", SetLastError=true)] static extern bool HidD_GetPreparsedData(IntPtr device, out IntPtr data);
        [DllImport("hid.dll", SetLastError=true)] static extern bool HidD_FreePreparsedData(IntPtr data);
        [DllImport("hid.dll")] static extern int HidP_GetCaps(IntPtr data, out HidCaps caps);
        [DllImport("setupapi.dll", SetLastError=true)] static extern IntPtr SetupDiGetClassDevs(ref Guid guid, IntPtr enumerator, IntPtr hwnd, uint flags);
        [DllImport("setupapi.dll", SetLastError=true)] static extern bool SetupDiEnumDeviceInterfaces(IntPtr set, IntPtr deviceInfo, ref Guid guid, uint index, ref InterfaceData data);
        [DllImport("setupapi.dll", CharSet=CharSet.Unicode, SetLastError=true)] static extern bool SetupDiGetDeviceInterfaceDetail(IntPtr set, ref InterfaceData data, IntPtr detail, uint detailSize, out uint requiredSize, IntPtr deviceInfo);
        [DllImport("setupapi.dll", SetLastError=true)] static extern bool SetupDiDestroyDeviceInfoList(IntPtr set);
        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)] static extern IntPtr CreateFile(string name, uint access, uint share, IntPtr security, uint creation, uint flags, IntPtr template);
        [DllImport("kernel32.dll", SetLastError=true)] static extern bool ReadFile(IntPtr file, IntPtr buffer, uint length, out uint read, ref Overlapped overlapped);
        [DllImport("kernel32.dll", SetLastError=true)] static extern bool WriteFile(IntPtr file, IntPtr buffer, uint length, out uint written, ref Overlapped overlapped);
        [DllImport("kernel32.dll", SetLastError=true)] static extern IntPtr CreateEvent(IntPtr security, bool manualReset, bool initialState, string name);
        [DllImport("kernel32.dll", SetLastError=true)] static extern uint WaitForSingleObject(IntPtr handle, uint milliseconds);
        [DllImport("kernel32.dll", SetLastError=true)] static extern bool GetOverlappedResult(IntPtr file, ref Overlapped overlapped, out uint transferred, bool wait);
        [DllImport("kernel32.dll", SetLastError=true)] static extern bool CancelIoEx(IntPtr file, ref Overlapped overlapped);
        [DllImport("kernel32.dll", SetLastError=true)] static extern bool CloseHandle(IntPtr handle);

        static bool Transfer(IntPtr file, byte[] bytes, bool write, int timeoutMs, out byte[] received) {
            received = null;
            IntPtr memory = Marshal.AllocHGlobal(bytes.Length);
            IntPtr signal = CreateEvent(IntPtr.Zero, true, false, null);
            if (signal == IntPtr.Zero) { Marshal.FreeHGlobal(memory); return false; }
            try {
                if (write) Marshal.Copy(bytes, 0, memory, bytes.Length);
                var ov = new Overlapped { Event = signal };
                uint transferred;
                bool ok = write ? WriteFile(file, memory, (uint)bytes.Length, out transferred, ref ov)
                                : ReadFile(file, memory, (uint)bytes.Length, out transferred, ref ov);
                if (!ok && Marshal.GetLastWin32Error() != ErrorIoPending) return false;
                if (!ok) {
                    uint wait = WaitForSingleObject(signal, (uint)timeoutMs);
                    if (wait != WaitObject0) {
                        CancelIoEx(file, ref ov);
                        GetOverlappedResult(file, ref ov, out transferred, true);
                        return false;
                    }
                    if (!GetOverlappedResult(file, ref ov, out transferred, false)) return false;
                }
                if (!write) { received = new byte[transferred]; Marshal.Copy(memory, received, 0, (int)transferred); }
                return true;
            } finally { CloseHandle(signal); Marshal.FreeHGlobal(memory); }
        }

        static bool TryQuery(string path, out bool connected, out string diagnostic) {
            connected = false;
            diagnostic = "";
            IntPtr file = CreateFile(path, GenericRead | GenericWrite, ShareRead | ShareWrite,
                IntPtr.Zero, OpenExisting, FileFlagOverlapped, IntPtr.Zero);
            if (file == new IntPtr(-1)) { diagnostic = "Open HID interface failed; Win32 error " + Marshal.GetLastWin32Error(); return false; }
            try {
                IntPtr preparsed;
                if (!HidD_GetPreparsedData(file, out preparsed)) { diagnostic = "Read HID descriptor failed; Win32 error " + Marshal.GetLastWin32Error(); return false; }
                HidCaps caps;
                try {
                    int status = HidP_GetCaps(preparsed, out caps);
                    if (status < 0) { diagnostic = "Read HID capabilities failed; status 0x" + status.ToString("X8"); return false; }
                }
                finally { HidD_FreePreparsedData(preparsed); }
                if (caps.UsagePage != 0xFF00 || caps.Usage != 0x0001) { diagnostic = "Skipped HID interface usage 0x" + caps.UsagePage.ToString("X4") + ":0x" + caps.Usage.ToString("X4"); return false; }
                if (caps.OutputReportByteLength < 3 || caps.InputReportByteLength < 2) { diagnostic = "HID interface report sizes are unsupported."; return false; }
                byte[] command = new byte[caps.OutputReportByteLength];
                command[0] = 0; command[1] = 0x41; command[2] = 0xAA;
                byte[] reply;
                if (!Transfer(file, command, true, 250, out reply)) { diagnostic = "Send headset status query failed; Win32 error " + Marshal.GetLastWin32Error(); return false; }
                System.Threading.Thread.Sleep(100);
                DateTime until = DateTime.UtcNow.AddMilliseconds(300);
                while (DateTime.UtcNow < until) {
                    if (!Transfer(file, new byte[caps.InputReportByteLength], false, 75, out reply)) continue;
                    for (int i = 0; i + 1 < reply.Length; i++) {
                        if (reply[i] == 0x04 && reply[i + 1] == 0x02) { connected = true; return true; }
                        if (reply[i] == 0x02 && reply[i + 1] == 0x02) { connected = false; return true; }
                    }
                }
                diagnostic = "Status query sent, but no 0x04/0x02 headset connection reply arrived.";
                return false;
            } finally { CloseHandle(file); }
        }

        // Returns 1=connected, 0=off, -1=transmitter/reply unavailable.
        public static int GetArctisConnectionState() {
            Guid hidGuid; HidD_GetHidGuid(out hidGuid);
            IntPtr set = SetupDiGetClassDevs(ref hidGuid, IntPtr.Zero, IntPtr.Zero, DigcfPresent | DigcfDeviceInterface);
            if (set == new IntPtr(-1)) { lastDiagnostic = "Enumerate HID interfaces failed; Win32 error " + Marshal.GetLastWin32Error(); return -1; }
            try {
                int matchingPaths = 0;
                string lastPathDiagnostic = "No matching HID path found for USB ID 1038:1290.";
                for (uint index = 0; ; index++) {
                    var data = new InterfaceData { Size = Marshal.SizeOf(typeof(InterfaceData)) };
                    if (!SetupDiEnumDeviceInterfaces(set, IntPtr.Zero, ref hidGuid, index, ref data)) break;
                    uint needed;
                    SetupDiGetDeviceInterfaceDetail(set, ref data, IntPtr.Zero, 0, out needed, IntPtr.Zero);
                    if (needed == 0) continue;
                    IntPtr detail = Marshal.AllocHGlobal((int)needed);
                    try {
                        Marshal.WriteInt32(detail, IntPtr.Size == 8 ? 8 : 6);
                        if (!SetupDiGetDeviceInterfaceDetail(set, ref data, detail, needed, out needed, IntPtr.Zero)) continue;
                        // cbSize is 8 on x64, but DevicePath starts immediately
                        // after its 4-byte DWORD on both architectures.
                        string path = Marshal.PtrToStringUni(IntPtr.Add(detail, 4));
                        if (path.IndexOf("VID_1038&PID_1290", StringComparison.OrdinalIgnoreCase) < 0) continue;
                        matchingPaths++;
                        bool connected;
                        string diagnostic;
                        if (TryQuery(path, out connected, out diagnostic)) { lastDiagnostic = "Arctis headset " + (connected ? "connected." : "off."); return connected ? 1 : 0; }
                        lastPathDiagnostic = diagnostic;
                    } finally { Marshal.FreeHGlobal(detail); }
                }
                lastDiagnostic = matchingPaths == 0 ? lastPathDiagnostic : lastPathDiagnostic + " Matching HID paths: " + matchingPaths;
                return -1;
            } finally { SetupDiDestroyDeviceInfoList(set); }
        }
        // A50 Gen 5 reports whether the headset is on its base. This is a
        // docking signal and does not indicate the power state off the base.
        public static int GetA50Gen5DockState() {
            Guid guid; HidD_GetHidGuid(out guid);
            IntPtr set = SetupDiGetClassDevs(ref guid, IntPtr.Zero, IntPtr.Zero, DigcfPresent | DigcfDeviceInterface);
            if (set == new IntPtr(-1)) { lastDiagnostic = "Cannot enumerate HID interfaces."; return -1; }
            try {
                for (uint index = 0; ; index++) {
                    var data = new InterfaceData { Size = Marshal.SizeOf(typeof(InterfaceData)) };
                    if (!SetupDiEnumDeviceInterfaces(set, IntPtr.Zero, ref guid, index, ref data)) break;
                    uint needed;
                    SetupDiGetDeviceInterfaceDetail(set, ref data, IntPtr.Zero, 0, out needed, IntPtr.Zero);
                    if (needed == 0) continue;
                    IntPtr detail = Marshal.AllocHGlobal((int)needed);
                    try {
                        Marshal.WriteInt32(detail, IntPtr.Size == 8 ? 8 : 6);
                        if (!SetupDiGetDeviceInterfaceDetail(set, ref data, detail, needed, out needed, IntPtr.Zero)) continue;
                        string path = Marshal.PtrToStringUni(IntPtr.Add(detail, 4));
                        if (path.IndexOf("VID_046D&PID_0B1C", StringComparison.OrdinalIgnoreCase) < 0) continue;
                        IntPtr file = CreateFile(path, GenericRead | GenericWrite, ShareRead | ShareWrite,
                            IntPtr.Zero, OpenExisting, FileFlagOverlapped, IntPtr.Zero);
                        if (file == new IntPtr(-1)) continue;
                        try {
                            IntPtr preparsed;
                            if (!HidD_GetPreparsedData(file, out preparsed)) continue;
                            HidCaps caps;
                            try { if (HidP_GetCaps(preparsed, out caps) < 0) continue; }
                            finally { HidD_FreePreparsedData(preparsed); }
                            if (caps.UsagePage != 0xFF32 || caps.Usage != 0x74 ||
                                caps.OutputReportByteLength < 6 || caps.InputReportByteLength < 9) continue;
                            byte[] request = new byte[caps.OutputReportByteLength];
                            request[0] = 0x02; request[1] = 0x0c; request[2] = 0x03;
                            request[4] = 0x06; request[5] = 0x0c;
                            byte[] reply;
                            if (!Transfer(file, request, true, 250, out reply)) continue;
                            DateTime until = DateTime.UtcNow.AddMilliseconds(350);
                            while (DateTime.UtcNow < until) {
                                if (!Transfer(file, new byte[caps.InputReportByteLength], false, 75, out reply)) continue;
                                if (reply.Length >= 9 && reply[0] == 0x02 && reply[1] == 0x0c &&
                                    reply[2] >= 6 && reply[3] == 0 && reply[4] == 0x06 &&
                                    reply[6] <= 100 && reply[8] <= 1) {
                                    lastDiagnostic = reply[8] == 1 ? "A50 headset docked." : "A50 headset undocked.";
                                    return reply[8] == 1 ? 0 : 1;
                                }
                            }
                        } finally { CloseHandle(file); }
                    } finally { Marshal.FreeHGlobal(detail); }
                }
                lastDiagnostic = "A50 Gen 5 dock status unavailable.";
                return -1;
            } finally { SetupDiDestroyDeviceInfoList(set); }
        }
    }

    // Checks published release metadata without blocking the UI thread.
    public static class ReleaseClient {
        public static volatile bool Busy;
        public static volatile string Result;
        public static volatile string Error;
        public static volatile bool DownloadBusy;
        public static volatile string DownloadPath;
        public static volatile string DownloadError;
        public static void BeginDownload(string repository, string version, string digest, string destination) {
            if (!System.Text.RegularExpressions.Regex.IsMatch(repository ?? "", @"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$") ||
                !System.Text.RegularExpressions.Regex.IsMatch(version ?? "", @"^\d+\.\d+\.\d+$") ||
                !System.Text.RegularExpressions.Regex.IsMatch(digest ?? "", @"^sha256:[0-9a-fA-F]{64}$"))
                throw new ArgumentException("The release download information is incomplete.");
            if (DownloadBusy) return;
            DownloadPath = null; DownloadError = null; DownloadBusy = true;
            System.Threading.ThreadPool.QueueUserWorkItem(delegate {
                try {
                    System.Net.ServicePointManager.SecurityProtocol |= (System.Net.SecurityProtocolType)3072;
                    string asset = "SoundShift-Windows-v" + version + ".zip";
                    string url = "https://github.com/" + repository + "/releases/download/v" + version + "/" + asset;
                    var request = (System.Net.HttpWebRequest)System.Net.WebRequest.Create(url);
                    request.UserAgent = "SoundShift-Updater";
                    request.Timeout = 60000;
                    request.ReadWriteTimeout = 60000;
                    using (var response = request.GetResponse()) {
                        if (response.ContentLength > 67108864) throw new InvalidDataException("The update ZIP is larger than expected.");
                        using (var input = response.GetResponseStream())
                        using (var output = new FileStream(destination, FileMode.CreateNew, FileAccess.Write, FileShare.None)) {
                            byte[] buffer = new byte[65536];
                            int count;
                            long total = 0;
                            while ((count = input.Read(buffer, 0, buffer.Length)) > 0) {
                                total += count;
                                if (total > 67108864) throw new InvalidDataException("The update ZIP is larger than expected.");
                                output.Write(buffer, 0, count);
                            }
                        }
                    }
                    using (var sha = System.Security.Cryptography.SHA256.Create())
                    using (var stream = File.OpenRead(destination)) {
                        string actual = "sha256:" + BitConverter.ToString(sha.ComputeHash(stream)).Replace("-", "").ToLowerInvariant();
                        if (!String.Equals(actual, digest, StringComparison.OrdinalIgnoreCase))
                            throw new InvalidDataException("The downloaded ZIP did not match the release checksum.");
                    }
                    DownloadPath = destination;
                } catch (Exception ex) {
                    DownloadError = ex.Message;
                    try { if (File.Exists(destination)) File.Delete(destination); } catch { }
                } finally { DownloadBusy = false; }
            });
        }
        public static void Begin(string repository) {
            if (!System.Text.RegularExpressions.Regex.IsMatch(repository ?? "", @"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$"))
                throw new ArgumentException("Invalid GitHub repository.");
            if (Busy) return;
            Result = null; Error = null; Busy = true;
            System.Threading.ThreadPool.QueueUserWorkItem(delegate {
                try {
                    System.Net.ServicePointManager.SecurityProtocol |= (System.Net.SecurityProtocolType)3072;
                    var request = (System.Net.HttpWebRequest)System.Net.WebRequest.Create(
                        "https://api.github.com/repos/" + repository + "/releases/latest");
                    request.UserAgent = "SoundShift-UpdateCheck";
                    request.Accept = "application/vnd.github+json";
                    request.Timeout = 12000;
                    request.ReadWriteTimeout = 12000;
                    using (var response = request.GetResponse())
                    using (var reader = new System.IO.StreamReader(response.GetResponseStream()))
                        Result = reader.ReadToEnd();
                } catch (Exception ex) { Error = ex.Message; }
                finally { Busy = false; }
            });
        }
    }
}
'@
    } catch {
        Add-Type -AssemblyName System.Windows.Forms
        [System.Windows.Forms.MessageBox]::Show("SoundShift couldn't initialize its Windows audio support.`r`n$($_.Exception.Message)", 'SoundShift', 'OK', 'Error') | Out-Null
        exit 1
    }
}

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
trap {
    [System.Windows.MessageBox]::Show("SoundShift couldn't start.`r`n$($_.Exception.Message)", 'SoundShift', 'OK', 'Error') | Out-Null
    exit 1
}

$settingsDirectory = Join-Path $env:LOCALAPPDATA 'SoundShift'
$settingsPath = Join-Path $settingsDirectory 'settings.json'
$legacySettingsPath = Join-Path (Join-Path $env:LOCALAPPDATA 'AutoAudioSwitch') 'settings.json'
$settingsReadPath = if (Test-Path -LiteralPath $settingsPath) { $settingsPath } else { $legacySettingsPath }
$settings = [pscustomobject]@{
    HeadphoneId = ''
    HeadphoneName = $HeadphoneName
    SpeakerId = ''
    SpeakerName = $SpeakerName
    GracePeriodSeconds = $GracePeriodSeconds
    DetectionMode = 'Windows endpoint availability (generic)'
    SetHeadphoneVolume = $false
    HeadphoneVolume = 100
    SetSpeakerVolume = $false
    SpeakerVolume = 60
    DarkMode = $false
}
if (Test-Path -LiteralPath $settingsReadPath) {
    try {
        $saved = Get-Content -LiteralPath $settingsReadPath -Raw | ConvertFrom-Json
        foreach ($property in $saved.PSObject.Properties) {
            $settings | Add-Member -NotePropertyName $property.Name -NotePropertyValue $property.Value -Force
        }
    } catch {
        [System.Windows.MessageBox]::Show("Couldn't read saved settings. Defaults will be used.`r`n$($_.Exception.Message)", 'SoundShift', 'OK', 'Warning') | Out-Null
    }
}

$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="SoundShift" WindowStyle="None" ResizeMode="CanResize" Width="780" Height="900" MinWidth="480" MinHeight="450"
        WindowStartupLocation="CenterScreen" Background="#F5F6F9" FontFamily="Segoe UI"
        TextOptions.TextFormattingMode="Display" UseLayoutRounding="True">
  <Window.Resources>
    <DropShadowEffect x:Key="CardShadow" BlurRadius="25" ShadowDepth="4" Direction="270" Opacity="0.09" Color="#655786"/>
    <Style x:Key="CardStyle" TargetType="Border">
      <Setter Property="Background" Value="{DynamicResource Theme_FFFFFF}"/><Setter Property="CornerRadius" Value="22"/>
      <Setter Property="Padding" Value="24"/><Setter Property="Margin" Value="0,0,0,18"/>
      <Setter Property="Effect" Value="{StaticResource CardShadow}"/>
    </Style>
    <Style TargetType="ComboBox">
      <Setter Property="Height" Value="46"/><Setter Property="Padding" Value="13,8"/>
      <Setter Property="Background" Value="#FAFAFD"/><Setter Property="BorderBrush" Value="#E4E5ED"/>
      <Setter Property="BorderThickness" Value="1"/><Setter Property="FontSize" Value="14"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBox">
        <Grid>
          <Border x:Name="ComboBorder" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="11"/>
          <ContentPresenter Margin="{TemplateBinding Padding}" VerticalAlignment="Center" HorizontalAlignment="Left"
                            IsHitTestVisible="False" Content="{TemplateBinding SelectionBoxItem}"
                            ContentTemplate="{TemplateBinding SelectionBoxItemTemplate}"/>
          <ToggleButton Width="42" HorizontalAlignment="Right" Focusable="False" Background="Transparent" BorderThickness="0"
                        IsChecked="{Binding IsDropDownOpen, Mode=TwoWay, RelativeSource={RelativeSource TemplatedParent}}">
            <Path Data="M 0 0 L 5 5 L 10 0" Stroke="#737789" StrokeThickness="1.7" Width="10" Height="6" Stretch="Fill"/>
          </ToggleButton>
          <Popup x:Name="PART_Popup" Placement="Bottom" AllowsTransparency="True" Focusable="False"
                 IsOpen="{TemplateBinding IsDropDownOpen}" PopupAnimation="Fade">
            <Border Background="White" BorderBrush="#E4E5ED" BorderThickness="1" CornerRadius="11" Padding="4" MinWidth="{Binding ActualWidth, RelativeSource={RelativeSource TemplatedParent}}">
              <ScrollViewer MaxHeight="260"><ItemsPresenter/></ScrollViewer>
            </Border>
          </Popup>
        </Grid>
        <ControlTemplate.Triggers>
          <Trigger Property="IsKeyboardFocusWithin" Value="True"><Setter TargetName="ComboBorder" Property="BorderBrush" Value="#7166F5"/><Setter TargetName="ComboBorder" Property="BorderThickness" Value="2"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="ComboBorder" Property="Opacity" Value="0.55"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="ComboBoxItem">
      <Setter Property="Padding" Value="10,9"/><Setter Property="FontSize" Value="13"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="ComboBoxItem">
        <Border x:Name="ItemBorder" Background="Transparent" CornerRadius="7" Padding="{TemplateBinding Padding}">
          <ContentPresenter/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="ItemBorder" Property="Background" Value="#F0EFFF"/></Trigger>
          <Trigger Property="IsSelected" Value="True"><Setter TargetName="ItemBorder" Property="Background" Value="#E8E6FF"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="ChromeButtonStyle" TargetType="Button">
      <Setter Property="Width" Value="42"/><Setter Property="Height" Value="32"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Foreground" Value="{DynamicResource Theme_55596C}"/>
      <Setter Property="Cursor" Value="Hand"/><Setter Property="Focusable" Value="True"/>
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="ChromeButtonBorder" Background="{TemplateBinding Background}" CornerRadius="8">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="ChromeButtonBorder" Property="Background" Value="{DynamicResource Theme_F0EFFF}"/></Trigger>
          <Trigger Property="IsPressed" Value="True"><Setter TargetName="ChromeButtonBorder" Property="Opacity" Value="0.7"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style x:Key="CloseButtonStyle" TargetType="Button" BasedOn="{StaticResource ChromeButtonStyle}">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
        <Border x:Name="CloseBorder" Background="Transparent" CornerRadius="8">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="CloseBorder" Property="Background" Value="#D94B61"/><Setter Property="Foreground" Value="White"/></Trigger>
          <Trigger Property="IsPressed" Value="True"><Setter TargetName="CloseBorder" Property="Opacity" Value="0.7"/></Trigger>
        </ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <Style TargetType="Button">
      <Setter Property="Cursor" Value="Hand"/><Setter Property="Padding" Value="17,11"/>
      <Setter Property="FontSize" Value="13"/><Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="BorderThickness" Value="0"/><Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="Button"><Border x:Name="ButtonBorder" Background="{TemplateBinding Background}" CornerRadius="11" Padding="{TemplateBinding Padding}">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border><ControlTemplate.Triggers>
          <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="ButtonBorder" Property="Opacity" Value="0.88"/></Trigger>
          <Trigger Property="IsPressed" Value="True"><Setter TargetName="ButtonBorder" Property="Opacity" Value="0.74"/></Trigger>
          <Trigger Property="IsEnabled" Value="False"><Setter TargetName="ButtonBorder" Property="Opacity" Value="0.5"/></Trigger>
        </ControlTemplate.Triggers></ControlTemplate>
      </Setter.Value></Setter>
    </Style>
    <LinearGradientBrush x:Key="VolumeAccent" StartPoint="0,0" EndPoint="1,0"><GradientStop Color="#D96CAB" Offset="0"/><GradientStop Color="#8067ED" Offset="1"/></LinearGradientBrush>
    <Style x:Key="VolumeTrackButton" TargetType="RepeatButton">
      <Setter Property="Focusable" Value="False"/><Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="RepeatButton"><Border Background="Transparent"><Border Background="{TemplateBinding Background}" Height="5" CornerRadius="3" VerticalAlignment="Center"/></Border></ControlTemplate>
      </Setter.Value></Setter>
    </Style>
    <Style TargetType="Slider">
      <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Slider">
        <Grid>
          <Track x:Name="PART_Track" VerticalAlignment="Center">
            <Track.DecreaseRepeatButton><RepeatButton Style="{StaticResource VolumeTrackButton}" Background="{StaticResource VolumeAccent}" Command="{x:Static Slider.DecreaseLarge}"/></Track.DecreaseRepeatButton>
            <Track.IncreaseRepeatButton><RepeatButton Style="{StaticResource VolumeTrackButton}" Background="#E8EAF3" Command="{x:Static Slider.IncreaseLarge}"/></Track.IncreaseRepeatButton>
            <Track.Thumb><Thumb Width="21" Height="21"><Thumb.Template><ControlTemplate TargetType="Thumb">
              <Border CornerRadius="11" Background="#8067ED" BorderBrush="White" BorderThickness="2">
                <Border.Effect><DropShadowEffect BlurRadius="7" ShadowDepth="2" Opacity="0.22" Color="#655786"/></Border.Effect>
              </Border>
            </ControlTemplate></Thumb.Template></Thumb></Track.Thumb>
          </Track>
        </Grid>
        <ControlTemplate.Triggers><Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.45"/></Trigger></ControlTemplate.Triggers>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
  </Window.Resources>
  <Grid>
    <Grid.RowDefinitions><RowDefinition Height="48"/><RowDefinition Height="*"/></Grid.RowDefinitions>
    <Border BorderBrush="#E4E5ED" BorderThickness="0,0,0,1">
      <Grid>
        <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
        <Border x:Name="dragHeader" Background="Transparent" Padding="22,0,0,0">
          <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
            <Border Width="25" Height="25" CornerRadius="8" Background="#7868EA">
              <Path Data="M 2 9 L 5 9 M 7 5 L 7 13 M 11 2 L 11 16 M 15 6 L 15 12 M 19 9 L 21 9" Stroke="White" StrokeThickness="1.8" StrokeStartLineCap="Round" StrokeEndLineCap="Round" Width="19" Height="16" Stretch="Uniform" HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <TextBlock Text="SoundShift" FontSize="14" FontWeight="SemiBold" Foreground="#24263A" Margin="10,0,0,0" VerticalAlignment="Center"/>
          </StackPanel>
        </Border>
        <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center" Margin="0,0,10,0">
          <Button x:Name="diagnosticsButton" Style="{StaticResource ChromeButtonStyle}" Width="98" Content="Diagnostics" ToolTip="Open audio diagnostics" AutomationProperties.Name="Diagnostics" Margin="0,0,6,0"/>
          <Button x:Name="minimizeButton" Style="{StaticResource ChromeButtonStyle}" ToolTip="Minimize" AutomationProperties.Name="Minimize">
            <Path Data="M 1 6 L 13 6" Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}" StrokeThickness="1.5" Width="14" Height="12" Stretch="Uniform"/>
          </Button>
          <Button x:Name="maximizeButton" Style="{StaticResource ChromeButtonStyle}" ToolTip="Maximize" AutomationProperties.Name="Maximize">
            <Path x:Name="maximizeGlyph" Data="M 2 2 L 12 2 L 12 12 L 2 12 Z" Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}" StrokeThickness="1.5" Width="13" Height="13" Stretch="Uniform"/>
          </Button>
          <Button x:Name="closeButton" Style="{StaticResource CloseButtonStyle}" ToolTip="Close" AutomationProperties.Name="Close">
            <Path Data="M 2 2 L 12 12 M 12 2 L 2 12" Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}" StrokeThickness="1.5" Width="13" Height="13" Stretch="Uniform"/>
          </Button>
        </StackPanel>
      </Grid>
    </Border>
  <Viewbox Grid.Row="1" Stretch="Uniform" StretchDirection="Both" MaxWidth="1100" HorizontalAlignment="Center" VerticalAlignment="Center">
    <StackPanel Margin="30,26,30,24" Width="780">
      <Border CornerRadius="26" Padding="28" Margin="0,0,0,20" Effect="{StaticResource CardShadow}">
        <Border.Background><LinearGradientBrush StartPoint="0,0" EndPoint="1,1"><GradientStop Color="#627DEA" Offset="0"/><GradientStop Color="#876DEA" Offset="0.48"/><GradientStop Color="#C96EDB" Offset="1"/></LinearGradientBrush></Border.Background>
        <Grid MinHeight="140"><Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
          <StackPanel VerticalAlignment="Center">
            <TextBlock Text="AUDIO CONTROL" FontSize="11" FontWeight="Bold" Foreground="#E8DFFF"/>
            <TextBlock Text="SoundShift" FontSize="30" FontWeight="SemiBold" Foreground="White" Margin="0,6,0,4"/>
            <TextBlock x:Name="statusText" Text="Ready. Choose your devices and start monitoring." FontSize="14" Foreground="#F4EEFF" TextWrapping="Wrap"/>
          </StackPanel>
          <StackPanel Grid.Column="1" VerticalAlignment="Center" HorizontalAlignment="Center" Margin="22,0,0,0">
            <Grid Width="80" Height="80" HorizontalAlignment="Center">
              <Ellipse Fill="#25FFFFFF"/><Ellipse Margin="9" Stroke="#66FFFFFF" StrokeThickness="1"/>
              <Path Data="M 16 44 L 16 37 C 16 23 26 14 40 14 C 54 14 64 23 64 37 L 64 44 M 16 39 L 22 39 L 22 55 L 16 55 C 12 55 11 51 11 47 C 11 42 13 39 16 39 M 64 39 L 58 39 L 58 55 L 64 55 C 68 55 69 51 69 47 C 69 42 67 39 64 39" Stroke="White" StrokeThickness="2.5" StrokeLineJoin="Round" Margin="9" Stretch="Uniform"/>
            </Grid>
            <Border CornerRadius="12" Background="#33FFFFFF" Padding="10,5" Margin="0,8,0,0" HorizontalAlignment="Center">
              <TextBlock x:Name="statusBadge" Text="READY" FontSize="10" FontWeight="Bold" Foreground="White"/>
            </Border>
          </StackPanel>
        </Grid>
      </Border>

      <Border x:Name="devicesCard" Style="{StaticResource CardStyle}">
        <StackPanel>
          <Grid Margin="0,0,0,17"><Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
            <StackPanel><TextBlock Text="Playback devices" FontSize="17" FontWeight="SemiBold" Foreground="#24263A"/>
              <TextBlock Text="Choose the two outputs to switch between." FontSize="12" Foreground="#85899A" Margin="0,3,0,0"/></StackPanel>
            <Button x:Name="refreshButton" Grid.Column="1" Content="Refresh devices" Background="#F0EFFF" Foreground="#5D52D6" Padding="13,9"/>
          </Grid>
          <Border Background="#F3F1FF" CornerRadius="16" Padding="15" Margin="0,0,0,10">
            <Grid><Grid.ColumnDefinitions><ColumnDefinition Width="44"/><ColumnDefinition Width="12"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
              <Border Width="42" Height="42" CornerRadius="13" Background="#7868EA" VerticalAlignment="Top">
                <Path Data="M 3 15 L 3 11 C 3 5 7 2 13 2 C 19 2 23 5 23 11 L 23 15 M 3 13 L 7 13 L 7 21 L 3 21 Z M 23 13 L 19 13 L 19 21 L 23 21 Z" Stroke="White" StrokeThickness="1.8" StrokeLineJoin="Round" Width="25" Height="23" Stretch="Uniform"/>
              </Border>
              <StackPanel Grid.Column="2">
                <TextBlock Text="Headphones" FontSize="14" FontWeight="SemiBold" Foreground="#4E438C" Margin="1,0,0,7"/>
                <ComboBox x:Name="headCombo" DisplayMemberPath="Name"/>
              </StackPanel>
            </Grid>
          </Border>
          <Border Background="#FFF0F7" CornerRadius="16" Padding="15">
            <Grid><Grid.ColumnDefinitions><ColumnDefinition Width="44"/><ColumnDefinition Width="12"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
              <Border Width="42" Height="42" CornerRadius="13" Background="#DB70AC" VerticalAlignment="Top">
                <Path Data="M 2 9 L 8 9 L 14 4 L 14 22 L 8 17 L 2 17 Z M 18 9 C 22 12 22 15 18 18 M 21 5 C 28 10 28 17 21 22" Stroke="White" StrokeThickness="1.8" StrokeLineJoin="Round" Width="26" Height="23" Stretch="Uniform"/>
              </Border>
              <StackPanel Grid.Column="2">
                <TextBlock Text="Speakers" FontSize="14" FontWeight="SemiBold" Foreground="#944B79" Margin="1,0,0,7"/>
                <ComboBox x:Name="speakerCombo" DisplayMemberPath="Name"/>
              </StackPanel>
            </Grid>
          </Border>
        </StackPanel>
      </Border>

      <Border Style="{StaticResource CardStyle}">
        <StackPanel>
          <TextBlock Text="Switch behavior" FontSize="17" FontWeight="SemiBold" Foreground="#24263A"/>
          <TextBlock Text="A50 dock mode switches when placed on or lifted from the base." FontSize="12" Foreground="#85899A" Margin="0,3,0,16"/>
          <Grid><Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="22"/><ColumnDefinition Width="1.35*"/></Grid.ColumnDefinitions>
            <StackPanel Grid.Column="0">
              <TextBlock Text="Return delay" FontSize="12" FontWeight="SemiBold" Foreground="#55596C" Margin="1,0,0,8"/>
              <DockPanel>
                <TextBox x:Name="delayInput" Text="20" Width="95" Height="44" FontSize="15" Padding="12,10" VerticalContentAlignment="Center" Background="#FAFAFD" BorderBrush="#E4E5ED" BorderThickness="1"/>
                <TextBlock Text="seconds" Foreground="#85899A" VerticalAlignment="Center" Margin="10,0,0,0"/>
              </DockPanel>
            </StackPanel>
            <StackPanel Grid.Column="2">
              <TextBlock Text="Headset detection" FontSize="12" FontWeight="SemiBold" Foreground="#55596C" Margin="1,0,0,8"/>
              <ComboBox x:Name="modeCombo">
                <ComboBoxItem Content="Arctis Pro Wireless transmitter (HID)"/>
                <ComboBoxItem Content="Windows endpoint availability (generic)"/>
                <ComboBoxItem Content="ASTRO A40 / MixAmp (Windows device status)"/>
                <ComboBoxItem Content="Manual switching (wired headsets)"/>
                <ComboBoxItem Content="ASTRO A50 (Windows device status)"/>
                <ComboBoxItem Content="ASTRO A50 Gen 5 dock (experimental)"/>
              </ComboBox>
            </StackPanel>
          </Grid>
        </StackPanel>
      </Border>

      <Border Style="{StaticResource CardStyle}">
        <StackPanel>
          <TextBlock Text="Volume on switch" FontSize="17" FontWeight="SemiBold" Foreground="#24263A"/>
          <TextBlock Text="Optional. Leave these off to keep each device's current volume." FontSize="12" Foreground="#85899A" Margin="0,3,0,14"/>
          <StackPanel>
            <CheckBox x:Name="headVolumeCheck" Content="Set headphone volume" FontSize="13" Foreground="#55596C" Margin="1,0,0,4"/>
            <Grid Margin="0,0,0,14">
              <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="65"/></Grid.ColumnDefinitions>
              <Slider x:Name="headVolumeSlider" Minimum="0" Maximum="100" Value="100" IsEnabled="False" Height="32" IsMoveToPointEnabled="True" SmallChange="1" LargeChange="5" VerticalAlignment="Center"/>
              <StackPanel Grid.Column="1" Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center">
                <TextBox x:Name="headVolumeValue" Text="100" Width="39" TextAlignment="Right" Foreground="#5D52D6" BorderBrush="#E4E5ED" Padding="2,3"/>
                <TextBlock Text="%" Foreground="#5D52D6" VerticalAlignment="Center" Margin="3,0,0,0"/>
              </StackPanel>
            </Grid>
            <CheckBox x:Name="speakerVolumeCheck" Content="Set speaker volume" FontSize="13" Foreground="#55596C" Margin="1,0,0,4"/>
            <Grid>
              <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="65"/></Grid.ColumnDefinitions>
              <Slider x:Name="speakerVolumeSlider" Minimum="0" Maximum="100" Value="60" IsEnabled="False" Height="32" IsMoveToPointEnabled="True" SmallChange="1" LargeChange="5" VerticalAlignment="Center"/>
              <StackPanel Grid.Column="1" Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center">
                <TextBox x:Name="speakerVolumeValue" Text="60" Width="39" TextAlignment="Right" Foreground="#5D52D6" BorderBrush="#E4E5ED" Padding="2,3"/>
                <TextBlock Text="%" Foreground="#5D52D6" VerticalAlignment="Center" Margin="3,0,0,0"/>
              </StackPanel>
            </Grid>
          </StackPanel>
        </StackPanel>
      </Border>

      <DockPanel LastChildFill="False" Margin="0,2,0,4">
        <Button x:Name="themeButton" Content="Dark mode" Background="#F0EFFF" Foreground="#5D52D6" Padding="13,9" Margin="0,0,12,0"/>
        <Button x:Name="manualSwitchButton" Content="Switch output" Visibility="Collapsed" Background="#F0EFFF" Foreground="#5D52D6" Padding="13,9" Margin="0,0,12,0"/>
        <Button x:Name="updateButton" Content="Check for updates" Background="#F0EFFF" Foreground="#5D52D6" Padding="13,9" Margin="0,0,12,0"/>
        <TextBlock Text="Changes save automatically" Foreground="#85899A" VerticalAlignment="Center" Margin="2,0,0,0"/>
        <Button x:Name="startButton" DockPanel.Dock="Right" Content="Start monitoring" Background="#655CEB" Foreground="White" Padding="22,13"/>
      </DockPanel>
    </StackPanel>
  </Viewbox>
  </Grid>
</Window>
'@

# Use shared brushes so the theme can change without recreating the window.
$themeColors = @{
    'F5F6F9' = '171824'; 'FFFFFF' = '252638'; 'FAFAFD' = '303146'
    'E4E5ED' = '45475D'; '24263A' = 'F1F0FA'; '85899A' = 'A6A9BE'
    '55596C' = 'C7C9DC'; 'F3F1FF' = '302B49'; 'FFF0F7' = '402C40'
    '4E438C' = 'C7B9FF'; '944B79' = 'F2AED4'; 'F0EFFF' = '393452'
    '5D52D6' = 'B7AAFF'; 'E8E6FF' = '494165'; 'E8EAF3' = '494B60'
    '737789' = 'B3B5CB'
}
$themeKeys = @('F5F6F9','FFFFFF','FAFAFD','E4E5ED','24263A','85899A','55596C',
    'F3F1FF','FFF0F7','4E438C','944B79','F0EFFF','5D52D6','E8E6FF','E8EAF3','737789')
$brushDefinitions = ''
foreach ($key in $themeKeys) {
    $brushDefinitions += "<SolidColorBrush x:Key=`"Theme_$key`" Color=`"#$key`"/>"
    $xaml = $xaml.Replace("#$key", "{DynamicResource Theme_$key}")
}
$xaml = $xaml.Replace('Background="White"', 'Background="{DynamicResource Theme_FFFFFF}"')
$xaml = $xaml.Replace('<Window.Resources>', "<Window.Resources>$brushDefinitions")
$xaml = $xaml.Replace('<Style TargetType="ComboBox">', '<Style TargetType="ComboBox"><Setter Property="Foreground" Value="{DynamicResource Theme_24263A}"/>')
$xaml = $xaml.Replace('<Style TargetType="ComboBoxItem">', '<Style TargetType="ComboBoxItem"><Setter Property="Foreground" Value="{DynamicResource Theme_24263A}"/>')
$xaml = $xaml.Replace('<Style TargetType="Slider">', '<Style TargetType="TextBox"><Setter Property="Background" Value="{DynamicResource Theme_FAFAFD}"/><Setter Property="Foreground" Value="{DynamicResource Theme_24263A}"/></Style><Style TargetType="Slider">')
$window = [System.Windows.Markup.XamlReader]::Parse($xaml)
$workArea = [System.Windows.SystemParameters]::WorkArea
$window.MinWidth = [Math]::Min($window.MinWidth, $workArea.Width)
$window.MinHeight = [Math]::Min($window.MinHeight, $workArea.Height)
$window.Width = [Math]::Min($window.Width, [Math]::Max($window.MinWidth, $workArea.Width - 24))
$window.Height = [Math]::Min($window.Height, [Math]::Max($window.MinHeight, $workArea.Height - 24))
$chrome = [System.Windows.Shell.WindowChrome]::new()
$chrome.CaptionHeight = 0
$chrome.ResizeBorderThickness = [System.Windows.Thickness]::new(7)
$chrome.GlassFrameThickness = [System.Windows.Thickness]::new(0)
$chrome.UseAeroCaptionButtons = $false
[System.Windows.Shell.WindowChrome]::SetWindowChrome($window, $chrome)
$dragHeader = $window.FindName('dragHeader')
$minimizeButton = $window.FindName('minimizeButton')
$maximizeButton = $window.FindName('maximizeButton')
$maximizeGlyph = $window.FindName('maximizeGlyph')
$closeButton = $window.FindName('closeButton')
$toggleMaximize = {
    if ($window.WindowState -eq [System.Windows.WindowState]::Maximized) {
        $window.WindowState = [System.Windows.WindowState]::Normal
    } else {
        $window.WindowState = [System.Windows.WindowState]::Maximized
    }
}.GetNewClosure()
$minimizeButton.Add_Click({ $window.WindowState = [System.Windows.WindowState]::Minimized }.GetNewClosure())
$maximizeButton.Add_Click($toggleMaximize)
$closeButton.Add_Click({ $window.Close() }.GetNewClosure())
$window.Add_StateChanged({
    if ($window.WindowState -eq [System.Windows.WindowState]::Maximized) {
        $maximizeGlyph.Data = [System.Windows.Media.Geometry]::Parse('M 4 2 L 12 2 L 12 10 L 10 10 M 2 4 L 10 4 L 10 12 L 2 12 Z')
        $maximizeButton.ToolTip = 'Restore'
        [System.Windows.Automation.AutomationProperties]::SetName($maximizeButton, 'Restore')
    } elseif ($window.WindowState -eq [System.Windows.WindowState]::Normal) {
        $maximizeGlyph.Data = [System.Windows.Media.Geometry]::Parse('M 2 2 L 12 2 L 12 12 L 2 12 Z')
        $maximizeButton.ToolTip = 'Maximize'
        [System.Windows.Automation.AutomationProperties]::SetName($maximizeButton, 'Maximize')
    }
}.GetNewClosure())
$dragHeader.Add_MouseLeftButtonDown({
    param($sender, $eventArgs)
    if ($eventArgs.ClickCount -eq 2) {
        & $toggleMaximize
        return
    }
    if ($eventArgs.LeftButton -ne [System.Windows.Input.MouseButtonState]::Pressed) { return }
    if ($window.WindowState -eq [System.Windows.WindowState]::Maximized) {
        $position = $eventArgs.GetPosition($window)
        $fraction = $position.X / [Math]::Max(1, $window.ActualWidth)
        $screen = $window.PointToScreen($position)
        $dip = $window.Source.CompositionTarget.TransformFromDevice.Transform($screen)
        $window.WindowState = [System.Windows.WindowState]::Normal
        $window.Left = $dip.X - ($window.RestoreBounds.Width * $fraction)
        $window.Top = $dip.Y - 22
    }
    try { $window.DragMove() } catch [System.InvalidOperationException] { }
}.GetNewClosure())
$headCombo = $window.FindName('headCombo')
$speakerCombo = $window.FindName('speakerCombo')
$refreshButton = $window.FindName('refreshButton')
$delayInput = $window.FindName('delayInput')
$modeCombo = $window.FindName('modeCombo')
$headVolumeCheck = $window.FindName('headVolumeCheck')
$headVolumeSlider = $window.FindName('headVolumeSlider')
$headVolumeValue = $window.FindName('headVolumeValue')
$speakerVolumeCheck = $window.FindName('speakerVolumeCheck')
$speakerVolumeSlider = $window.FindName('speakerVolumeSlider')
$speakerVolumeValue = $window.FindName('speakerVolumeValue')
$statusText = $window.FindName('statusText')
$statusBadge = $window.FindName('statusBadge')
$startButton = $window.FindName('startButton')
$manualSwitchButton = $window.FindName('manualSwitchButton')
$updateButton = $window.FindName('updateButton')
$updateButton.ToolTip = "Installed version $appVersion"
$themeButton = $window.FindName('themeButton')
$applyTheme = {
    param([bool]$dark)
    foreach ($key in $themeKeys) {
        $color = if ($dark) { $themeColors[$key] } else { $key }
        $brush = [System.Windows.Media.SolidColorBrush]::new(
            [System.Windows.Media.ColorConverter]::ConvertFromString("#$color"))
        $window.Resources["Theme_$key"] = $brush
    }
    $themeButton.Content = if ($dark) { 'Light mode' } else { 'Dark mode' }
}.GetNewClosure()
& $applyTheme ([bool]$settings.DarkMode)

$delayInput.Text = [string]$settings.GracePeriodSeconds
$headVolumeCheck.IsChecked = [bool]$settings.SetHeadphoneVolume
$headVolumeSlider.Value = [Math]::Min(100, [Math]::Max(0, [int]$settings.HeadphoneVolume))
$headVolumeSlider.IsEnabled = [bool]$settings.SetHeadphoneVolume
$headVolumeValue.Text = [string][int]$headVolumeSlider.Value
$speakerVolumeCheck.IsChecked = [bool]$settings.SetSpeakerVolume
$speakerVolumeSlider.Value = [Math]::Min(100, [Math]::Max(0, [int]$settings.SpeakerVolume))
$speakerVolumeSlider.IsEnabled = [bool]$settings.SetSpeakerVolume
$speakerVolumeValue.Text = [string][int]$speakerVolumeSlider.Value
$modeNames = @('Arctis Pro Wireless transmitter (HID)', 'Windows endpoint availability (generic)',
    'ASTRO A40 / MixAmp (Windows device status)', 'Manual switching (wired headsets)',
    'ASTRO A50 (Windows device status)', 'ASTRO A50 Gen 5 dock (experimental)')
$modeIndex = [Array]::IndexOf($modeNames, [string]$settings.DetectionMode)
if ($modeIndex -lt 0) { $modeIndex = 1 }
$modeCombo.SelectedIndex = $modeIndex

$appState = @{ Monitoring = $false; HeadphoneId = ''; SpeakerId = ''; HeadphoneName = ''; SpeakerName = '';
    Delay = 20; DetectionMode = ''; SetHeadphoneVolume = $false; HeadphoneVolume = 100;
    SetSpeakerVolume = $false; SpeakerVolume = 60; WasActive = $false; SwitchBackAt = $null;
    OffSince = $null; ExpectedDefaultId = ''; LoadingDevices = $true; StartupHandled = $false }
$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds($PollIntervalMilliseconds)
$autoSaveTimer = New-Object System.Windows.Threading.DispatcherTimer
$autoSaveTimer.Interval = [TimeSpan]::FromMilliseconds(450)
$updateTimer = New-Object System.Windows.Threading.DispatcherTimer
$updateTimer.Interval = [TimeSpan]::FromMilliseconds(250)
$updateState = @{ Manual = $false; Phase = 'check'; Workspace = ''; Release = $null }

$checkForUpdates = {
    param([bool]$manual)
    if ($releaseRepository -notmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$') {
        if ($manual) {
            [System.Windows.MessageBox]::Show('Update checks are not configured for this build.', 'SoundShift', 'OK', 'Information') | Out-Null
        }
        return
    }
    if ([SoundShift.ReleaseClient]::Busy) { return }
    $updateState.Manual = $manual
    $updateState.Phase = 'check'
    try {
        [SoundShift.ReleaseClient]::Begin($releaseRepository)
        $updateButton.IsEnabled = $false
        $updateTimer.Start()
    } catch {
        if ($manual) { [System.Windows.MessageBox]::Show($_.Exception.Message, 'SoundShift updates', 'OK', 'Warning') | Out-Null }
    }
}.GetNewClosure()
$beginUpdateInstall = {
    param($release)
    try {
        $tag = ([string]$release.tag_name).TrimStart('v')
        $version = [version]$tag
        $assetName = "SoundShift-Windows-v$version.zip"
        $asset = @($release.assets | Where-Object { $_.name -eq $assetName }) | Select-Object -First 1
        if (-not $asset -or [string]$asset.digest -notmatch '^sha256:[0-9a-fA-F]{64}$') {
            throw 'This release has no usable ZIP or SHA-256 checksum.'
        }
        $updateRoot = Join-Path $settingsDirectory 'Updates'
        New-Item -ItemType Directory -Path $updateRoot -Force | Out-Null
        $workspace = Join-Path $updateRoot ('update-' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $workspace | Out-Null
        $zipPath = Join-Path $workspace $assetName
        [SoundShift.ReleaseClient]::BeginDownload($releaseRepository, $version.ToString(), [string]$asset.digest, $zipPath)
        $updateState.Phase = 'download'
        $updateState.Workspace = $workspace
        $updateState.Release = $release
        $updateButton.Content = 'Downloading update...'
        $updateButton.IsEnabled = $false
        $updateTimer.Start()
    } catch {
        throw "Couldn't start the update. $($_.Exception.Message)"
    }
}.GetNewClosure()

$updateTimer.Add_Tick({
    if ($updateState.Phase -eq 'download') {
        if ([SoundShift.ReleaseClient]::DownloadBusy) { return }
    } elseif ([SoundShift.ReleaseClient]::Busy) { return }
    $updateTimer.Stop()
    try {
        if ($updateState.Phase -eq 'download') {
            if ([SoundShift.ReleaseClient]::DownloadError) { throw [SoundShift.ReleaseClient]::DownloadError }
            $zipPath = [string][SoundShift.ReleaseClient]::DownloadPath
            if (-not $zipPath -or -not (Test-Path -LiteralPath $zipPath -PathType Leaf)) {
                throw 'The verified update ZIP was not found.'
            }
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $archive = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
            try {
                $entries = @($archive.Entries | Where-Object { $_.FullName -eq 'SoundShift/SoundShift.exe' })
                if ($entries.Count -ne 1 -or $entries[0].Length -lt 4096 -or $entries[0].Length -gt 52428800) {
                    throw 'The ZIP does not contain a valid SoundShift executable.'
                }
                $stagedExe = Join-Path $updateState.Workspace 'SoundShift.exe'
                $entryStream = $entries[0].Open()
                $stagedOutput = [IO.File]::Open($stagedExe, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
                try { $entryStream.CopyTo($stagedOutput) } finally { $stagedOutput.Dispose(); $entryStream.Dispose() }
            } finally { $archive.Dispose() }

            $targetExe = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
            $helperExe = Join-Path $updateState.Workspace 'SoundShift-Updater.exe'
            Copy-Item -LiteralPath $targetExe -Destination $helperExe
            $quoteArgument = { param([string]$value) '"' + $value.Replace('"','\"') + '"' }.GetNewClosure()
            $arguments = @('--apply-update', $stagedExe, $targetExe, [string]$SoundShiftProcessId, $updateState.Workspace)
            $argumentLine = (($arguments | ForEach-Object { & $quoteArgument ([string]$_) }) -join ' ')
            $start = New-Object System.Diagnostics.ProcessStartInfo
            $start.FileName = $helperExe
            $start.Arguments = $argumentLine
            $start.WorkingDirectory = $updateState.Workspace
            $start.UseShellExecute = $false
            [Diagnostics.Process]::Start($start) | Out-Null
            $updateButton.Content = 'Installing...'
            $window.Close()
            return
        }

        if ([SoundShift.ReleaseClient]::Error) { throw [SoundShift.ReleaseClient]::Error }
        $release = [SoundShift.ReleaseClient]::Result | ConvertFrom-Json
        $tag = ([string]$release.tag_name).TrimStart('v')
        $latest = [version]$tag
        if ($latest -gt $appVersion) {
            $answer = [System.Windows.MessageBox]::Show(
                "SoundShift $latest is available. Download, install, and restart now?",
                'SoundShift update', 'YesNo', 'Information')
            if ($answer -eq [System.Windows.MessageBoxResult]::Yes) {
                & $beginUpdateInstall $release
                return
            }
        } elseif ($updateState.Manual) {
            [System.Windows.MessageBox]::Show("You are running the latest version ($appVersion).", 'SoundShift updates', 'OK', 'Information') | Out-Null
        }
        $updateButton.Content = 'Check for updates'
        $updateButton.IsEnabled = $true
    } catch {
        $updateButton.Content = 'Check for updates'
        $updateButton.IsEnabled = $true
        $message = "The automatic update couldn't finish. $($_.Exception.Message)" + [Environment]::NewLine + [Environment]::NewLine + 'Open the release page to download it manually?'
        $answer = [System.Windows.MessageBox]::Show($message, 'SoundShift update', 'YesNo', 'Warning')
        if ($answer -eq [System.Windows.MessageBoxResult]::Yes) {
            [System.Diagnostics.Process]::Start("https://github.com/$releaseRepository/releases/latest") | Out-Null
        }
    }
}.GetNewClosure())
$updateButton.Add_Click({ & $checkForUpdates $true }.GetNewClosure())

$diagnosticState = @{ History = [System.Collections.Generic.Queue[string]]::new(); Last = '' }
$setStatus = {
    param([string]$message, [string]$badge = '')
    if ($diagnosticState.Last -ne $message) {
        $diagnosticState.Last = $message
        $diagnosticState.History.Enqueue(("[{0:HH:mm:ss}] {1}" -f [DateTime]::Now, $message))
        while ($diagnosticState.History.Count -gt 100) { [void]$diagnosticState.History.Dequeue() }
    }
    $statusText.Text = $message
    if ($badge) { $statusBadge.Text = $badge }
}.GetNewClosure()

$diagnosticsButton = $window.FindName('diagnosticsButton')
$cleanDiagnosticText = {
    param([string]$text)
    if (-not $text) { return '' }
    $text = [regex]::Replace($text, '(?i)([a-z]:\\|\\\\)[^\r\n]*', '[local path omitted]')
    $text = [regex]::Replace($text, '(?i)\{[0-9a-f]{8}-[0-9a-f-]{27}\}', '[device ID omitted]')
    return $text
}.GetNewClosure()

$makeDiagnosticReport = {
    param([bool]$runHardwareCheck)
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add('SoundShift diagnostics')
    $lines.Add("Version: $appVersion")
    try {
        $os = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop
        $lines.Add("Windows: $($os.ProductName), $($os.DisplayVersion), build $($os.CurrentBuildNumber)")
    } catch { $lines.Add("Windows: $([Environment]::OSVersion.Version)") }
    $lines.Add("64-bit process: $([Environment]::Is64BitProcess)")
    $lines.Add("Monitoring: $($timer.IsEnabled)")
    $lines.Add("Detection mode: $($modeCombo.SelectedItem.Content)")
    $lines.Add("Return delay: $($delayInput.Text) seconds")
    $lines.Add("Selected headphones: $($headCombo.SelectedItem.Name)")
    $lines.Add("Selected speakers: $($speakerCombo.SelectedItem.Name)")
    $lines.Add("Current status: $(& $cleanDiagnosticText $statusText.Text)")
    $lines.Add('')
    $lines.Add('Default playback output')
    try { $lines.Add((& $cleanDiagnosticText ([SoundShift.Audio]::GetDefault().Name))) }
    catch { $lines.Add("Unavailable: $(& $cleanDiagnosticText $_.Exception.Message)") }
    $lines.Add('')
    $lines.Add('Active playback outputs')
    try {
        $devices = @([SoundShift.Audio]::GetRenderEndpoints())
        if ($devices.Count -eq 0) { $lines.Add('No active outputs found.') }
        foreach ($device in $devices) { $lines.Add("- $(& $cleanDiagnosticText $device.Name)") }
    } catch { $lines.Add("Could not enumerate outputs: $(& $cleanDiagnosticText $_.Exception.Message)") }
    $lines.Add('')
    $lines.Add('Headset check')
    if (-not $runHardwareCheck) {
        $lines.Add('Select Run checks to test the configured detection mode.')
    } elseif ($modeCombo.SelectedIndex -eq 5) {
        try {
            $state = [SoundShift.HeadsetHid]::GetA50Gen5DockState()
            $lines.Add("A50 Gen 5 result: $([SoundShift.HeadsetHid]::LastDiagnostic) (code $state)")
        } catch { $lines.Add("A50 check failed: $(& $cleanDiagnosticText $_.Exception.Message)") }
    } elseif ($modeCombo.SelectedIndex -eq 0) {
        try {
            $state = [SoundShift.HeadsetHid]::GetArctisConnectionState()
            $lines.Add("Arctis result: $([SoundShift.HeadsetHid]::LastDiagnostic) (code $state)")
        } catch { $lines.Add("Arctis check failed: $(& $cleanDiagnosticText $_.Exception.Message)") }
    } else {
        $lines.Add('This mode uses Windows playback availability or manual switching.')
        $lines.Add('An ASTRO base or wired headset may stay connected while the headset is off.')
    }
    $lines.Add('')
    $lines.Add('Recent status changes')
    if ($diagnosticState.History.Count -eq 0) { $lines.Add('No status changes recorded yet.') }
    foreach ($entry in $diagnosticState.History.ToArray()) { $lines.Add((& $cleanDiagnosticText $entry)) }
    return ($lines -join [Environment]::NewLine)
}.GetNewClosure()

$diagnosticXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="SoundShift diagnostics" Width="700" Height="540" MinWidth="480" MinHeight="360"
        WindowStartupLocation="CenterOwner" FontFamily="Segoe UI">
  <Grid Margin="20">
    <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
    <StackPanel Margin="0,0,0,12">
      <TextBlock x:Name="diagnosticTitle" Text="Audio diagnostics" FontSize="22" FontWeight="SemiBold"/>
      <TextBlock x:Name="diagnosticHint" Text="Run checks, review the report, then copy, save, or share it to GitHub." TextWrapping="Wrap" Margin="0,5,0,0"/>
    </StackPanel>
    <TextBox x:Name="reportBox" Grid.Row="1" IsReadOnly="False" AcceptsReturn="True" AcceptsTab="False"
             TextWrapping="Wrap" VerticalScrollBarVisibility="Auto" FontFamily="Consolas" FontSize="12" Padding="10"/>
    <WrapPanel Grid.Row="2" Margin="0,12,0,0">
      <Button x:Name="runChecks" Content="Run checks" Padding="14,8" Margin="0,0,8,0"/>
      <Button x:Name="copyReport" Content="Copy report" Padding="14,8" Margin="0,0,8,0"/>
      <Button x:Name="saveReport" Content="Save as text" Padding="14,8" Margin="0,0,8,0"/>
      <Button x:Name="shareReport" Content="Share to GitHub" Padding="14,8" Margin="0,0,8,0"/>
      <Button x:Name="closeReport" Content="Close" Padding="14,8"/>
    </WrapPanel>
  </Grid>
</Window>
'@

$makeIssueDraft = {
    param([string]$report)
    if ($releaseRepository -notmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$') {
        throw 'GitHub sharing is not configured for this build.'
    }
    $newline = [Environment]::NewLine
    $title = [Uri]::EscapeDataString('SoundShift diagnostics')
    $base = "https://github.com/$releaseRepository/issues/new?title=$title&body="
    $limit = [Math]::Min(12000, $report.Length)
    while ($true) {
        $truncated = $limit -lt $report.Length
        $excerpt = $report.Substring(0, $limit)
        $body = '## SoundShift diagnostic report' + $newline + $newline + '~~~' + $newline + $excerpt + $newline + '~~~'
        if ($truncated) {
            $body += $newline + $newline + 'The full report is on the clipboard. Replace the excerpt above with it if needed.'
        }
        $url = $base + [Uri]::EscapeDataString($body)
        if ($url.Length -le 5500 -or $limit -le 256) {
            return @{ Url = $url; NeedsClipboard = $truncated }
        }
        $limit = [Math]::Max(256, [int][Math]::Floor($limit * 0.75))
    }
}.GetNewClosure()

$diagnosticsButton.Add_Click({
    try {

        $dialog = [System.Windows.Markup.XamlReader]::Parse($diagnosticXaml)
        $dialog.Owner = $window
        $reportBox = $dialog.FindName('reportBox')
        if ($settings.DarkMode) {
            $dialog.Background = $window.Resources['Theme_F5F6F9']
            $dialog.FindName('diagnosticTitle').Foreground = $window.Resources['Theme_24263A']
            $dialog.FindName('diagnosticHint').Foreground = $window.Resources['Theme_55596C']
            $reportBox.Background = $window.Resources['Theme_FAFAFD']
            $reportBox.Foreground = $window.Resources['Theme_24263A']
        }
        $reportBox.Text = & $makeDiagnosticReport $false
        $dialog.FindName('runChecks').Add_Click({
            $reportBox.Text = & $makeDiagnosticReport $true
            $reportBox.ScrollToHome()
        }.GetNewClosure())
        $dialog.FindName('copyReport').Add_Click({
            try { [System.Windows.Clipboard]::SetText($reportBox.Text) }
            catch { [System.Windows.MessageBox]::Show('Could not copy the report. Try Save as text.', 'SoundShift', 'OK', 'Warning') | Out-Null }
        }.GetNewClosure())
        $dialog.FindName('saveReport').Add_Click({
            $save = New-Object Microsoft.Win32.SaveFileDialog
            $save.Title = 'Save SoundShift diagnostics'
            $save.Filter = 'Text files (*.txt)|*.txt'
            $save.FileName = 'SoundShift-diagnostics.txt'
            if ($save.ShowDialog($dialog)) {
                try { [IO.File]::WriteAllText($save.FileName, $reportBox.Text, [Text.UTF8Encoding]::new($false)) }
                catch { [System.Windows.MessageBox]::Show('Could not save the report.', 'SoundShift', 'OK', 'Warning') | Out-Null }
            }
        }.GetNewClosure())
        $dialog.FindName('shareReport').Add_Click({
            try {
                $draft = & $makeIssueDraft $reportBox.Text
                $notice = 'This opens a public GitHub issue draft. Review the report for personal device names before submitting. You will need to sign in to GitHub and select Submit new issue.'
                if ($draft.NeedsClipboard) {
                    $notice += ' The full report will also be copied to your clipboard because the draft is too long.'
                }
                $answer = [System.Windows.MessageBox]::Show($dialog, $notice, 'Share SoundShift diagnostics', 'YesNo', 'Information')
                if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { return }
                if ($draft.NeedsClipboard) { [System.Windows.Clipboard]::SetText($reportBox.Text) }
                [System.Diagnostics.Process]::Start($draft.Url) | Out-Null
            } catch {
                [System.Windows.MessageBox]::Show($dialog, "Could not open the GitHub draft. $($_.Exception.Message)", 'SoundShift', 'OK', 'Warning') | Out-Null
            }
        }.GetNewClosure())
        $dialog.FindName('closeReport').Add_Click({ $dialog.Close() }.GetNewClosure())
        [void]$dialog.ShowDialog()
    } catch { & $setStatus "Diagnostics could not open: $($_.Exception.Message)" 'ERROR' }
}.GetNewClosure())

$saveSettings = {
    $parsedDelay = 0
    if (-not [int]::TryParse([string]$delayInput.Text, [ref]$parsedDelay) -or $parsedDelay -lt 0 -or $parsedDelay -gt 3600) {
        & $setStatus 'Enter a return delay from 0 to 3600 seconds.' 'CHECK SETTINGS'
        return $false
    }
    if ($headCombo.SelectedItem) {
        $settings.HeadphoneId = $headCombo.SelectedItem.Id
        $settings.HeadphoneName = $headCombo.SelectedItem.Name
    }
    if ($speakerCombo.SelectedItem) {
        $settings.SpeakerId = $speakerCombo.SelectedItem.Id
        $settings.SpeakerName = $speakerCombo.SelectedItem.Name
    }
    $settings.GracePeriodSeconds = $parsedDelay
    if ($modeCombo.SelectedIndex -ge 0) { $settings.DetectionMode = $modeNames[$modeCombo.SelectedIndex] }
    $settings.SetHeadphoneVolume = [bool]$headVolumeCheck.IsChecked
    $settings.HeadphoneVolume = [int]$headVolumeSlider.Value
    $settings.SetSpeakerVolume = [bool]$speakerVolumeCheck.IsChecked
    $settings.SpeakerVolume = [int]$speakerVolumeSlider.Value
    New-Item -ItemType Directory -Path $settingsDirectory -Force | Out-Null
    $json = ConvertTo-Json -InputObject $settings -Depth 4
    [System.IO.File]::WriteAllText($settingsPath, $json, [System.Text.UTF8Encoding]::new($false))
    return $true
}.GetNewClosure()

$refreshDevices = {
    $appState.LoadingDevices = $true
    $oldHeadId = [string]$settings.HeadphoneId
    $oldSpeakerId = [string]$settings.SpeakerId
    if ($headCombo.SelectedItem) { $oldHeadId = $headCombo.SelectedItem.Id }
    if ($speakerCombo.SelectedItem) { $oldSpeakerId = $speakerCombo.SelectedItem.Id }
    try { $devices = @([SoundShift.Audio]::GetRenderEndpoints()) }
    catch {
        $appState.LoadingDevices = $false
        & $setStatus "Couldn't read playback devices: $($_.Exception.Message)" 'DEVICE ERROR'
        return
    }
    $headCombo.ItemsSource = $null
    $speakerCombo.ItemsSource = $null
    $headCombo.ItemsSource = $devices
    $speakerCombo.ItemsSource = $devices
    $headIndex = -1; $speakerIndex = -1
    for ($i = 0; $i -lt $devices.Length; $i++) {
        if ($devices[$i].Id -eq $oldHeadId) { $headIndex = $i }
        if ($devices[$i].Id -eq $oldSpeakerId) { $speakerIndex = $i }
        if ($headIndex -lt 0 -and $settings.HeadphoneName -and $devices[$i].Name -eq $settings.HeadphoneName) { $headIndex = $i }
        if ($speakerIndex -lt 0 -and $settings.SpeakerName -and $devices[$i].Name -eq $settings.SpeakerName) { $speakerIndex = $i }
    }
    if ($speakerIndex -lt 0 -and $devices.Length -gt 0) {
        try {
            $current = [SoundShift.Audio]::GetDefault()
            $selectedHeadId = if ($headIndex -ge 0) { $devices[$headIndex].Id } else { '' }
            for ($i = 0; $i -lt $devices.Length; $i++) {
                if ($devices[$i].Id -eq $current.Id -and $devices[$i].Id -ne $selectedHeadId) { $speakerIndex = $i; break }
            }
        } catch { }
    }
    if ($headIndex -ge 0) { $headCombo.SelectedIndex = $headIndex }
    if ($speakerIndex -ge 0) { $speakerCombo.SelectedIndex = $speakerIndex }
    $appState.LoadingDevices = $false
    if ($devices.Length -eq 0) { & $setStatus 'No active playback devices found. Connect or enable an output, then refresh.' 'NO DEVICES' }
    elseif ($headIndex -lt 0 -or $speakerIndex -lt 0) { & $setStatus 'Playback devices loaded. Choose a headphone and speaker output.' 'CHOOSE DEVICES' }
    else { & $setStatus 'Playback devices ready. Adjust settings or start monitoring.' 'READY' }
}.GetNewClosure()

$refreshButton.Add_Click($refreshDevices)
$headVolumeCheck.Add_Checked({ $headVolumeSlider.IsEnabled = $true }.GetNewClosure())
$headVolumeCheck.Add_Unchecked({ $headVolumeSlider.IsEnabled = $false }.GetNewClosure())
$speakerVolumeCheck.Add_Checked({ $speakerVolumeSlider.IsEnabled = $true }.GetNewClosure())
$speakerVolumeCheck.Add_Unchecked({ $speakerVolumeSlider.IsEnabled = $false }.GetNewClosure())

$syncRuntimeSettings = {
    if (-not $timer.IsEnabled) { return }
    if ($headCombo.SelectedItem) {
        $appState.HeadphoneId = $headCombo.SelectedItem.Id
        $appState.HeadphoneName = $headCombo.SelectedItem.Name
    }
    if ($speakerCombo.SelectedItem) {
        $appState.SpeakerId = $speakerCombo.SelectedItem.Id
        $appState.SpeakerName = $speakerCombo.SelectedItem.Name
    }
    $appState.Delay = [int]$settings.GracePeriodSeconds
    $appState.DetectionMode = [string]$settings.DetectionMode
    $appState.SetHeadphoneVolume = [bool]$settings.SetHeadphoneVolume
    $appState.HeadphoneVolume = [int]$settings.HeadphoneVolume
    $appState.SetSpeakerVolume = [bool]$settings.SetSpeakerVolume
    $appState.SpeakerVolume = [int]$settings.SpeakerVolume
    if ($null -ne $appState.OffSince) { $appState.SwitchBackAt = $appState.OffSince.AddSeconds($appState.Delay) }
    if ($appState.WasActive -and $appState.SetHeadphoneVolume -and $appState.HeadphoneId) {
        $current = [SoundShift.Audio]::GetDefault()
        if ($current.Id -eq $appState.ExpectedDefaultId -and $current.Id -eq $appState.HeadphoneId) {
            [SoundShift.Audio]::SetVolume($appState.HeadphoneId, $appState.HeadphoneVolume)
        }
    }
}.GetNewClosure()

$autoSaveTimer.Add_Tick({
    $autoSaveTimer.Stop()
    if ($appState.LoadingDevices) { return }
    try {
        if (& $saveSettings) {
            & $syncRuntimeSettings
            if ($timer.IsEnabled) { & $setStatus 'Settings saved and applied while monitoring.' 'MONITORING' }
            else { & $setStatus 'Changes saved automatically.' 'SAVED' }
        }
    } catch { & $setStatus "Couldn't save settings: $($_.Exception.Message)" 'SAVE ERROR' }
}.GetNewClosure())
$queueAutoSave = {
    if ($appState.LoadingDevices) { return }
    $autoSaveTimer.Stop()
    $autoSaveTimer.Start()
}.GetNewClosure()
$themeButton.Add_Click({
    $settings.DarkMode = -not [bool]$settings.DarkMode
    & $applyTheme ([bool]$settings.DarkMode)
    & $queueAutoSave
}.GetNewClosure())
$headCombo.Add_SelectionChanged({
    if (-not $appState.LoadingDevices -and $headCombo.SelectedItem) {
        if ($headCombo.SelectedItem.Name -like '*Arctis Pro Wireless Game*') {
            $modeCombo.SelectedIndex = 0
        } elseif ($headCombo.SelectedItem.Name -match 'A50') {
            if ($modeCombo.SelectedIndex -ne 5 -and $modeCombo.SelectedIndex -ne 3) { $modeCombo.SelectedIndex = 4 }
        } elseif ($headCombo.SelectedItem.Name -match 'ASTRO|MixAmp') {
            $modeCombo.SelectedIndex = 2
        } elseif ($modeCombo.SelectedIndex -ne 3) {
            $modeCombo.SelectedIndex = 1
        }
    }
    & $queueAutoSave
}.GetNewClosure())
$speakerCombo.Add_SelectionChanged($queueAutoSave)
$delayInput.Add_TextChanged($queueAutoSave)
$updateManualButton = {
    $manualSwitchButton.Visibility = if ($modeCombo.SelectedIndex -eq 3) {
        [System.Windows.Visibility]::Visible
    } else { [System.Windows.Visibility]::Collapsed }
}.GetNewClosure()
& $updateManualButton
$modeCombo.Add_SelectionChanged({
    & $updateManualButton
    & $queueAutoSave
}.GetNewClosure())
$manualSwitchButton.Add_Click({
    try {
        if (-not $headCombo.SelectedItem -or -not $speakerCombo.SelectedItem -or
            $headCombo.SelectedItem.Id -eq $speakerCombo.SelectedItem.Id) {
            & $setStatus 'Choose two different playback devices first.' 'CHOOSE DEVICES'
            return
        }
        $current = [SoundShift.Audio]::GetDefault()
        $toHeadphones = $current.Id -ne $headCombo.SelectedItem.Id
        $target = if ($toHeadphones) { $headCombo.SelectedItem } else { $speakerCombo.SelectedItem }
        $available = @([SoundShift.Audio]::GetRenderEndpoints() | Where-Object { $_.Id -eq $target.Id })
        if ($available.Count -eq 0) {
            & $setStatus 'The selected output is unavailable. Connect it and try again.' 'OUTPUT UNAVAILABLE'
            return
        }
        [SoundShift.Audio]::SetDefault($target.Id)
        if ($timer.IsEnabled) { $appState.ExpectedDefaultId = $target.Id }
        if ($toHeadphones -and $headVolumeCheck.IsChecked) {
            [SoundShift.Audio]::SetVolume($target.Id, [int]$headVolumeSlider.Value)
        } elseif (-not $toHeadphones -and $speakerVolumeCheck.IsChecked) {
            [SoundShift.Audio]::SetVolume($target.Id, [int]$speakerVolumeSlider.Value)
        }
        & $setStatus "Switched to $($target.Name)." $(if ($toHeadphones) { 'HEADPHONES' } else { 'SPEAKERS' })
    } catch { & $setStatus "Switch error: $($_.Exception.Message)" 'ERROR' }
}.GetNewClosure())
$headVolumeCheck.Add_Checked($queueAutoSave)
$headVolumeCheck.Add_Unchecked($queueAutoSave)
$speakerVolumeCheck.Add_Checked($queueAutoSave)
$speakerVolumeCheck.Add_Unchecked($queueAutoSave)
$headVolumeSlider.Add_ValueChanged({
    if (-not $headVolumeValue.IsKeyboardFocusWithin) { $headVolumeValue.Text = [string][int]$headVolumeSlider.Value }
    & $queueAutoSave
}.GetNewClosure())
$speakerVolumeSlider.Add_ValueChanged({
    if (-not $speakerVolumeValue.IsKeyboardFocusWithin) { $speakerVolumeValue.Text = [string][int]$speakerVolumeSlider.Value }
    & $queueAutoSave
}.GetNewClosure())

$commitVolume = {
    param($field, $slider, $check)
    $value = 0
    $inputText = $field.Text.Trim().TrimEnd('%').Trim()
    if ([int]::TryParse($inputText, [ref]$value) -and $value -ge 0 -and $value -le 100) {
        if ([int]$slider.Value -ne $value) {
            $check.IsChecked = $true
            $slider.Value = $value
            & $queueAutoSave
        }
        $field.Text = [string]$value
    } else {
        $field.Text = [string][int]$slider.Value
        & $setStatus 'Enter a volume from 0 to 100.' 'CHECK VOLUME'
    }
}.GetNewClosure()
$headVolumeValue.Add_LostKeyboardFocus({ & $commitVolume $headVolumeValue $headVolumeSlider $headVolumeCheck }.GetNewClosure())
$speakerVolumeValue.Add_LostKeyboardFocus({ & $commitVolume $speakerVolumeValue $speakerVolumeSlider $speakerVolumeCheck }.GetNewClosure())
$headVolumeValue.Add_PreviewKeyDown({
    param($sender, $eventArgs)
    if ($eventArgs.Key -eq [System.Windows.Input.Key]::Enter) {
        & $commitVolume $headVolumeValue $headVolumeSlider $headVolumeCheck
        $eventArgs.Handled = $true
    }
}.GetNewClosure())
$speakerVolumeValue.Add_PreviewKeyDown({
    param($sender, $eventArgs)
    if ($eventArgs.Key -eq [System.Windows.Input.Key]::Enter) {
        & $commitVolume $speakerVolumeValue $speakerVolumeSlider $speakerVolumeCheck
        $eventArgs.Handled = $true
    }
}.GetNewClosure())

$toggleMonitoring = {
    if ($timer.IsEnabled) {
        $timer.Stop()
        $startButton.Content = 'Start monitoring'
        $appState.Monitoring = $false
        & $setStatus 'Monitoring stopped. The current playback device was left as-is.' 'READY'
        return
    }
    if ($null -eq $headCombo.SelectedItem -or $null -eq $speakerCombo.SelectedItem) {
        & $setStatus 'Select both a headphone output and a speaker output first.' 'CHOOSE DEVICES'
        return
    }
    if ($headCombo.SelectedItem.Id -eq $speakerCombo.SelectedItem.Id) {
        & $setStatus 'Choose two different playback devices.' 'CHOOSE DEVICES'
        return
    }
    try { if (-not (& $saveSettings)) { return } }
    catch { & $setStatus "Couldn't save settings: $($_.Exception.Message)" 'SAVE ERROR'; return }
    $appState.HeadphoneId = $headCombo.SelectedItem.Id
    $appState.SpeakerId = $speakerCombo.SelectedItem.Id
    $appState.HeadphoneName = $headCombo.SelectedItem.Name
    $appState.SpeakerName = $speakerCombo.SelectedItem.Name
    $appState.Delay = [int]$settings.GracePeriodSeconds
    $appState.DetectionMode = [string]$settings.DetectionMode
    $appState.SetHeadphoneVolume = [bool]$settings.SetHeadphoneVolume
    $appState.HeadphoneVolume = [int]$settings.HeadphoneVolume
    $appState.SetSpeakerVolume = [bool]$settings.SetSpeakerVolume
    $appState.SpeakerVolume = [int]$settings.SpeakerVolume
    $appState.WasActive = $false
    $appState.SwitchBackAt = $null
    $appState.OffSince = $null
    $appState.ExpectedDefaultId = [SoundShift.Audio]::GetDefault().Id
    $startButton.Content = 'Stop monitoring'
    $appState.Monitoring = $true
    & $setStatus "Monitoring $($appState.HeadphoneName). Waiting for headset status…" 'MONITORING'
    $timer.Start()
}.GetNewClosure()
$startButton.Add_Click($toggleMonitoring)

$timer.Add_Tick({
    try {
        $endpoints = @([SoundShift.Audio]::GetRenderEndpoints())
        $headphone = $endpoints | Where-Object { $_.Id -eq $appState.HeadphoneId } | Select-Object -First 1
        $current = [SoundShift.Audio]::GetDefault()
        if ($appState.ExpectedDefaultId -and $current.Id -ne $appState.ExpectedDefaultId) {
            $timer.Stop()
            $appState.Monitoring = $false
            $appState.WasActive = $false
            $appState.SwitchBackAt = $null
            $appState.OffSince = $null
            $appState.ExpectedDefaultId = $current.Id
            $startButton.Content = 'Start monitoring'
            & $setStatus 'Playback output changed outside SoundShift. Monitoring stopped and your selection was left alone.' 'STOPPED'
            return
        }
        if ($appState.DetectionMode -eq 'Manual switching (wired headsets)') {
            & $setStatus 'Manual mode. Use Switch output to change devices.' 'MANUAL'
            return
        }
        if ($appState.DetectionMode -eq 'Arctis Pro Wireless transmitter (HID)') {
            $radioState = [SoundShift.HeadsetHid]::GetArctisConnectionState()
            if ($radioState -lt 0) {
                $appState.SwitchBackAt = $null
                & $setStatus "Waiting for Arctis transmitter: $([SoundShift.HeadsetHid]::LastDiagnostic)" 'WAITING'
                return
            }
            $active = $radioState -eq 1
        } elseif ($appState.DetectionMode -eq 'ASTRO A50 Gen 5 dock (experimental)') {
            $dockState = [SoundShift.HeadsetHid]::GetA50Gen5DockState()
            if ($dockState -lt 0) {
                $appState.SwitchBackAt = $null
                $appState.OffSince = $null
                & $setStatus 'A50 Gen 5 dock status unavailable. Check the USB connection.' 'WAITING'
                return
            }
            $active = $dockState -eq 1
        } else {
            $active = $null -ne $headphone -and $headphone.State -eq 1
        }
        if ($active) {
            $appState.SwitchBackAt = $null
            $appState.OffSince = $null
            if ($null -eq $headphone) { & $setStatus 'Headset is on, but the selected headphone output is unavailable.' 'OUTPUT UNAVAILABLE'; return }
            if (-not $appState.WasActive -or $current.Id -ne $appState.HeadphoneId) {
                [SoundShift.Audio]::SetDefault($appState.HeadphoneId)
                $appState.ExpectedDefaultId = $appState.HeadphoneId
                if ($appState.SetHeadphoneVolume) { [SoundShift.Audio]::SetVolume($appState.HeadphoneId, $appState.HeadphoneVolume) }
                $volumeNote = if ($appState.SetHeadphoneVolume) { " at $($appState.HeadphoneVolume)%" } else { '' }
                & $setStatus "Switched to $($appState.HeadphoneName)$volumeNote." 'HEADPHONES'
            } else { & $setStatus "Headphones active: $($appState.HeadphoneName)." 'HEADPHONES' }
            $appState.WasActive = $true
        } elseif ($appState.WasActive) {
            if ($null -eq $appState.OffSince) { $appState.OffSince = [DateTime]::Now }
            if ($null -eq $appState.SwitchBackAt) { $appState.SwitchBackAt = $appState.OffSince.AddSeconds($appState.Delay) }
            $remaining = [Math]::Max(0, [int][Math]::Ceiling(($appState.SwitchBackAt - [DateTime]::Now).TotalSeconds))
            if ($remaining -le 0) {
                [SoundShift.Audio]::SetDefault($appState.SpeakerId)
                $appState.ExpectedDefaultId = $appState.SpeakerId
                if ($appState.SetSpeakerVolume) { [SoundShift.Audio]::SetVolume($appState.SpeakerId, $appState.SpeakerVolume) }
                $volumeNote = if ($appState.SetSpeakerVolume) { " at $($appState.SpeakerVolume)%" } else { '' }
                & $setStatus "Switched back to $($appState.SpeakerName)$volumeNote." 'SPEAKERS'
                $appState.WasActive = $false
                $appState.SwitchBackAt = $null
                $appState.OffSince = $null
            } else { & $setStatus "Headset off. Returning to speakers in $remaining seconds." 'WAITING' }
        } else { & $setStatus 'Monitoring. Headset is off; speaker output is ready.' 'MONITORING' }
    } catch { & $setStatus "Switch error: $($_.Exception.Message)" 'ERROR' }
}.GetNewClosure())

$window.Add_Closing({
    $updateTimer.Stop()
    $autoSaveTimer.Stop()
    try { & $saveSettings } catch { }
    $timer.Stop()
}.GetNewClosure())
$window.Add_ContentRendered({
    if ($appState.StartupHandled) { return }
    $appState.StartupHandled = $true
    & $checkForUpdates $false
    & $refreshDevices
    $headMatches = $headCombo.SelectedItem -and ($headCombo.SelectedItem.Id -eq $settings.HeadphoneId -or $headCombo.SelectedItem.Name -eq $settings.HeadphoneName)
    $speakerMatches = $speakerCombo.SelectedItem -and ($speakerCombo.SelectedItem.Id -eq $settings.SpeakerId -or $speakerCombo.SelectedItem.Name -eq $settings.SpeakerName)
    if ($headMatches -and $speakerMatches -and $headCombo.SelectedItem.Id -ne $speakerCombo.SelectedItem.Id) {
        & $toggleMonitoring
    } elseif ($headCombo.SelectedItem -and $speakerCombo.SelectedItem) {
        & $setStatus 'Confirm the playback devices, then start monitoring.' 'CHECK DEVICES'
    }
}.GetNewClosure())
[void]$window.ShowDialog()
