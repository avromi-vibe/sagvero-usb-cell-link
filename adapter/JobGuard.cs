using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;

namespace UsbCellLink {
    public sealed class JobGuard : IDisposable {
        [StructLayout(LayoutKind.Sequential)] struct Basic {
            public long ProcessTime,JobTime;
            public uint Flags;
            public UIntPtr MinimumWorkingSet,MaximumWorkingSet;
            public uint ActiveProcesses;
            public UIntPtr Affinity;
            public uint Priority,Scheduling;
        }
        [StructLayout(LayoutKind.Sequential)] struct IoCounters { public ulong ReadOps,WriteOps,OtherOps,ReadBytes,WriteBytes,OtherBytes; }
        [StructLayout(LayoutKind.Sequential)] struct Limits {
            public Basic Basic;
            public IoCounters Io;
            public UIntPtr ProcessMemory,JobMemory,PeakProcessMemory,PeakJobMemory;
        }
        [DllImport("kernel32.dll",SetLastError=true,CharSet=CharSet.Unicode)] static extern IntPtr CreateJobObject(IntPtr security,string name);
        [DllImport("kernel32.dll",SetLastError=true)] static extern bool SetInformationJobObject(IntPtr job,int info,IntPtr value,uint size);
        [DllImport("kernel32.dll",SetLastError=true)] static extern bool AssignProcessToJobObject(IntPtr job,IntPtr process);
        [DllImport("kernel32.dll",SetLastError=true)] static extern bool TerminateJobObject(IntPtr job,uint code);
        [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);
        IntPtr handle;
        public JobGuard() {
            handle=CreateJobObject(IntPtr.Zero,null);
            if(handle==IntPtr.Zero)throw new Win32Exception(Marshal.GetLastWin32Error());
            Limits limits=new Limits();limits.Basic.Flags=0x2000; // KILL_ON_JOB_CLOSE
            int size=Marshal.SizeOf(typeof(Limits));IntPtr value=Marshal.AllocHGlobal(size);
            try {
                Marshal.StructureToPtr(limits,value,false);
                if(!SetInformationJobObject(handle,9,value,(uint)size))throw new Win32Exception(Marshal.GetLastWin32Error());
            }catch {CloseHandle(handle);handle=IntPtr.Zero;throw;}finally {Marshal.FreeHGlobal(value);}
        }
        public void Attach(Process process) {
            if(handle==IntPtr.Zero)throw new ObjectDisposedException("Adapter process job");
            if(!AssignProcessToJobObject(handle,process.Handle))throw new Win32Exception(Marshal.GetLastWin32Error(),"The adapter engine could not be placed in its exit-cleanup job. Network setup was aborted.");
        }
        public void Dispose() {
            if(handle==IntPtr.Zero)return;
            TerminateJobObject(handle,0);CloseHandle(handle);handle=IntPtr.Zero;
        }
    }
}
