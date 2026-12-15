using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using Microsoft.Win32.SafeHandles;

namespace UsbCellLink {
    // Accessory mode is the installed-app transport. Debug transport is opened
    // only explicitly by the no-install mode; no external executable is used.
    public sealed class DirectUsb : IDisposable {
        [StructLayout(LayoutKind.Sequential)] struct InterfaceData {
            public uint Size; public Guid ClassGuid; public uint Flags; public IntPtr Reserved;
        }
        [StructLayout(LayoutKind.Sequential, Pack = 1)] struct InterfaceDescriptor {
            public byte Length, Type, Number, Alternate, Endpoints, Class, Subclass, Protocol, String;
        }
        [StructLayout(LayoutKind.Sequential)] struct PipeInfo {
            public uint Type; public byte Id; public ushort MaxPacketSize; public byte Interval;
        }
        [StructLayout(LayoutKind.Sequential, Pack = 1)] struct SetupPacket {
            public byte Type, Request; public ushort Value, Index, Length;
        }
        [DllImport("setupapi.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern IntPtr SetupDiGetClassDevs(ref Guid guid, IntPtr enumerator, IntPtr parent, uint flags);
        [DllImport("setupapi.dll", SetLastError = true)]
        static extern bool SetupDiEnumDeviceInterfaces(IntPtr set, IntPtr device, ref Guid guid, uint index, ref InterfaceData data);
        [DllImport("setupapi.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern bool SetupDiGetDeviceInterfaceDetail(IntPtr set, ref InterfaceData data, IntPtr detail, uint size, out uint required, IntPtr info);
        [DllImport("setupapi.dll")] static extern bool SetupDiDestroyDeviceInfoList(IntPtr set);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern SafeFileHandle CreateFile(string path, uint access, uint share, IntPtr security, uint creation, uint flags, IntPtr template);
        [DllImport("winusb.dll", SetLastError = true)] static extern bool WinUsb_Initialize(SafeFileHandle file, out IntPtr usb);
        [DllImport("winusb.dll")] static extern bool WinUsb_Free(IntPtr usb);
        [DllImport("winusb.dll", SetLastError = true)] static extern bool WinUsb_QueryInterfaceSettings(IntPtr usb, byte alternate, out InterfaceDescriptor descriptor);
        [DllImport("winusb.dll", SetLastError = true)] static extern bool WinUsb_QueryPipe(IntPtr usb, byte alternate, byte index, out PipeInfo pipe);
        [DllImport("winusb.dll", SetLastError = true)] static extern bool WinUsb_ControlTransfer(IntPtr usb, SetupPacket setup, byte[] buffer, uint length, out uint transferred, IntPtr overlapped);
        [DllImport("winusb.dll", SetLastError = true)] static extern bool WinUsb_ReadPipe(IntPtr usb, byte pipe, byte[] buffer, uint length, out uint transferred, IntPtr overlapped);
        [DllImport("winusb.dll", SetLastError = true)] static extern bool WinUsb_WritePipe(IntPtr usb, byte pipe, byte[] buffer, uint length, out uint transferred, IntPtr overlapped);
        [DllImport("winusb.dll", SetLastError = true)] static extern bool WinUsb_SetPipePolicy(IntPtr usb, byte pipe, uint policy, uint size, ref uint value);
        [DllImport("winusb.dll", SetLastError = true)] static extern bool WinUsb_AbortPipe(IntPtr usb, byte pipe);

        static readonly Guid[] InterfaceGuids = {
            new Guid("F72FE0D4-CBCB-407D-8814-9ED673D0DD6B"),
            new Guid("A5DCBF10-6530-11D2-901F-00C04FB951ED"),
            new Guid("4097C7BB-3DA1-4D4F-A6BE-8025DA76F3CA")
        };
        SafeFileHandle file;
        IntPtr usb;
        byte inputPipe, outputPipe;
        readonly object readGate = new object(), writeGate = new object();
        int disposed;
        bool debugEnabled;
        public string Path { get; private set; }
        public bool IsAccessory { get; private set; }
        public bool IsDebugInterface { get; private set; }
        public int InputPacketSize { get; private set; }
        public int OutputPacketSize { get; private set; }

        public static string[] FindPaths() {
            HashSet<string> paths = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (Guid entry in InterfaceGuids) {
                Guid guid = entry;
                IntPtr set = SetupDiGetClassDevs(ref guid, IntPtr.Zero, IntPtr.Zero, 0x12);
                if (set == new IntPtr(-1)) continue;
                try {
                    for (uint index = 0; ; index++) {
                        InterfaceData data = new InterfaceData { Size = (uint)Marshal.SizeOf(typeof(InterfaceData)) };
                        if (!SetupDiEnumDeviceInterfaces(set, IntPtr.Zero, ref guid, index, ref data)) {
                            int error = Marshal.GetLastWin32Error();
                            if (error != 259) throw new Win32Exception(error);
                            break;
                        }
                        uint size;
                        SetupDiGetDeviceInterfaceDetail(set, ref data, IntPtr.Zero, 0, out size, IntPtr.Zero);
                        IntPtr detail = Marshal.AllocHGlobal((int)size);
                        try {
                            Marshal.WriteInt32(detail, IntPtr.Size == 8 ? 8 : 6);
                            if (!SetupDiGetDeviceInterfaceDetail(set, ref data, detail, size, out size, IntPtr.Zero))
                                throw new Win32Exception(Marshal.GetLastWin32Error());
                            string path = Marshal.PtrToStringUni(IntPtr.Add(detail, 4));
                            string lower = path.ToLowerInvariant();
                            if (lower.Contains("vid_04e8&") || lower.Contains("vid_18d1&pid_2d00") || lower.Contains("vid_18d1&pid_2d01"))
                                paths.Add(path);
                        } finally { Marshal.FreeHGlobal(detail); }
                    }
                } finally { SetupDiDestroyDeviceInfoList(set); }
            }
            string[] result = new string[paths.Count]; paths.CopyTo(result); return result;
        }
        public static bool IsAccessoryPath(string path) {
            string lower = path.ToLowerInvariant();
            return lower.Contains("vid_18d1&pid_2d00") || lower.Contains("vid_18d1&pid_2d01");
        }
        public DirectUsb(string path) : this(path,false) { }
        public DirectUsb(string path,bool allowDebug) {
            Path = path;
            file = CreateFile(path, 0xC0000000, 3, IntPtr.Zero, 3, 0x40000000, IntPtr.Zero);
            try {
                if (file.IsInvalid) throw new Win32Exception(Marshal.GetLastWin32Error(), "Windows could not open the USB interface.");
                if (!WinUsb_Initialize(file, out usb)) throw new Win32Exception(Marshal.GetLastWin32Error(), "Windows could not initialize WinUSB for this interface.");
                InterfaceDescriptor descriptor;
                if (!WinUsb_QueryInterfaceSettings(usb, 0, out descriptor)) throw new Win32Exception(Marshal.GetLastWin32Error());
                IsDebugInterface=descriptor.Class==255 && descriptor.Subclass==66 && descriptor.Protocol==1;
                debugEnabled=allowDebug && IsDebugInterface;
                IsAccessory = IsAccessoryPath(path) && descriptor.Number == 0 &&
                    !(descriptor.Class == 255 && descriptor.Subclass == 66 && descriptor.Protocol == 1);
                if (IsAccessory || debugEnabled) {
                    for (byte index = 0; index < descriptor.Endpoints; index++) {
                        PipeInfo pipe;
                        if (!WinUsb_QueryPipe(usb, 0, index, out pipe)) throw new Win32Exception(Marshal.GetLastWin32Error());
                        if (pipe.Type != 2) continue;
                        if ((pipe.Id & 0x80) != 0) { inputPipe = pipe.Id; InputPacketSize = pipe.MaxPacketSize; }
                        else { outputPipe = pipe.Id; OutputPacketSize = pipe.MaxPacketSize; }
                    }
                    if (inputPipe == 0 || outputPipe == 0) throw new IOException("Accessory bulk endpoints were not found.");
                    uint timeout = 4000;
                    if (!WinUsb_SetPipePolicy(usb, inputPipe, 3, 4, ref timeout) ||
                        !WinUsb_SetPipePolicy(usb, outputPipe, 3, 4, ref timeout)) throw new Win32Exception(Marshal.GetLastWin32Error());
                    uint terminate = 1;
                    if (!WinUsb_SetPipePolicy(usb, outputPipe, 1, 4, ref terminate))
                        throw new Win32Exception(Marshal.GetLastWin32Error());
                }
            } catch { Dispose(); throw; }
        }
        byte[] Control(byte request, byte type, ushort index, byte[] data) {
            SetupPacket setup = new SetupPacket { Type = type, Request = request, Index = index, Length = (ushort)data.Length };
            uint count;
            if (!WinUsb_ControlTransfer(usb, setup, data, (uint)data.Length, out count, IntPtr.Zero))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            if (count != data.Length) throw new IOException("Incomplete USB control transfer.");
            return data;
        }
        public int GetProtocol() {
            byte[] value = Control(51, 0xC0, 0, new byte[2]);
            return value[0] | value[1] << 8;
        }
        public void StartAccessory() {
            StartAccessory(false);
        }
        public void StartAccessory(bool internet) {
            if (IsAccessory) return;
            if (GetProtocol() < 1) throw new IOException("The phone did not report accessory support.");
            string[] identity = { "USB Cell Link", internet ? "USB Cell Link Internet" : "USB Cell Link Direct", internet ? "USB internet sharing" : "Direct USB link check", internet ? "2" : "1", "", "USBCellLink" };
            for (ushort index = 0; index < identity.Length; index++)
                Control(52, 0x40, index, Encoding.UTF8.GetBytes(identity[index] + "\0"));
            Control(53, 0x40, 0, new byte[0]);
        }
        public string Ping() {
            if (!IsAccessory) throw new IOException("The phone is not in accessory mode.");
            byte[] nonce = new byte[16];
            using (RandomNumberGenerator random = RandomNumberGenerator.Create()) { random.GetBytes(nonce); }
            byte[] body = Encoding.ASCII.GetBytes("USB Cell Link/1 PING " + BitConverter.ToString(nonce));
            byte[] frame = LinkFrame.Encode(body);
            uint written;
            if (!WinUsb_WritePipe(usb, outputPipe, frame, (uint)frame.Length, out written, IntPtr.Zero))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            if (written != frame.Length) throw new IOException("Incomplete accessory write.");
            // Read at least one whole USB packet. WinUSB retains no truncated frame bytes here.
            byte[] packet = new byte[Math.Max(InputPacketSize, 1024)];
            uint received;
            if (!WinUsb_ReadPipe(usb, inputPipe, packet, (uint)packet.Length, out received, IntPtr.Zero))
                throw new Win32Exception(Marshal.GetLastWin32Error());
            byte[] response = LinkFrame.Decode(packet, (int)received);
            string expected = Encoding.ASCII.GetString(body).Replace(" PING ", " PONG ");
            if (Encoding.ASCII.GetString(response) != expected) throw new IOException("Unexpected accessory response.");
            return "Direct USB round trip verified. Internet forwarding is not enabled.";
        }
        public Stream OpenStream() {
            if (!IsAccessory || disposed != 0) throw new IOException("Accessory interface is not available.");
            return new UsbDataStream(this);
        }
        public Stream OpenDebugStream() {
            if(!debugEnabled || disposed!=0) throw new IOException("USB debugging interface is not available.");
            return new UsbDataStream(this);
        }
        int ReadPacket(byte[] buffer) {
            lock (readGate) {
                while (disposed == 0) {
                    uint count;
                    if (WinUsb_ReadPipe(usb, inputPipe, buffer, (uint)buffer.Length, out count, IntPtr.Zero)) {
                        if (count != 0) return (int)count;
                        continue;
                    }
                    int error = Marshal.GetLastWin32Error();
                    if (error != 121 || disposed != 0) throw new Win32Exception(error);
                }
                throw new ObjectDisposedException("USB connection");
            }
        }
        void WritePacket(byte[] buffer, int offset, int count) {
            lock (writeGate) {
                if (disposed != 0) throw new ObjectDisposedException("USB connection");
                byte[] packet = buffer;
                if (offset != 0 || count != buffer.Length) {
                    packet = new byte[count]; Buffer.BlockCopy(buffer, offset, packet, 0, count);
                }
                uint written;
                if (!WinUsb_WritePipe(usb, outputPipe, packet, (uint)count, out written, IntPtr.Zero))
                    throw new Win32Exception(Marshal.GetLastWin32Error());
                if (written != count) throw new IOException("Incomplete accessory write.");
            }
        }
        sealed class UsbDataStream : Stream {
            readonly DirectUsb owner;
            readonly byte[] packet = new byte[16384];
            int position, available;
            public UsbDataStream(DirectUsb owner) { this.owner = owner; }
            public override bool CanRead { get { return true; } }
            public override bool CanWrite { get { return true; } }
            public override bool CanSeek { get { return false; } }
            public override long Length { get { throw new NotSupportedException(); } }
            public override long Position { get { throw new NotSupportedException(); } set { throw new NotSupportedException(); } }
            public override int Read(byte[] buffer, int offset, int count) {
                if (count == 0) return 0;
                if (available == 0) { available = owner.ReadPacket(packet); position = 0; }
                int take = Math.Min(count, available);
                Buffer.BlockCopy(packet, position, buffer, offset, take);
                position += take; available -= take; return take;
            }
            public override void Write(byte[] buffer, int offset, int count) { owner.WritePacket(buffer, offset, count); }
            public override void Flush() { }
            public override long Seek(long offset, SeekOrigin origin) { throw new NotSupportedException(); }
            public override void SetLength(long value) { throw new NotSupportedException(); }
            protected override void Dispose(bool disposing) { if (disposing) owner.Dispose(); base.Dispose(disposing); }
        }
        public void Dispose() {
            if (Interlocked.Exchange(ref disposed, 1) != 0) return;
            if (usb != IntPtr.Zero && (IsAccessory || debugEnabled)) { WinUsb_AbortPipe(usb, inputPipe); WinUsb_AbortPipe(usb, outputPipe); }
            lock (readGate) lock (writeGate) {
                if (usb != IntPtr.Zero) { WinUsb_Free(usb); usb = IntPtr.Zero; }
                if (file != null) { file.Dispose(); file = null; }
            }
        }
    }
    public static class LinkFrame {
        public const int Maximum = 4096;
        public static byte[] Encode(byte[] body) {
            if (body.Length > Maximum) throw new IOException("USB frame too large.");
            byte[] result = new byte[8 + body.Length];
            result[0] = 85; result[1] = 67; result[2] = 76; result[3] = 49;
            for (int index = 0; index < 4; index++) result[4 + index] = (byte)(body.Length >> (index * 8));
            Buffer.BlockCopy(body, 0, result, 8, body.Length); return result;
        }
        public static byte[] Decode(byte[] frame, int count) {
            if (count < 8 || count > frame.Length || frame[0] != 85 || frame[1] != 67 || frame[2] != 76 || frame[3] != 49)
                throw new IOException("Invalid USB frame.");
            uint size = (uint)(frame[4] | frame[5] << 8 | frame[6] << 16 | frame[7] << 24);
            if (size > Maximum || count != size + 8) throw new IOException("Invalid USB frame length.");
            byte[] result = new byte[(int)size]; Buffer.BlockCopy(frame, 8, result, 0, (int)size); return result;
        }
    }
}
