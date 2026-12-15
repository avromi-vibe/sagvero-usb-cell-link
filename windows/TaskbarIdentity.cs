using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;

namespace UsbCellLink {
    public static class TaskbarIdentity {
        public const string AppId="Sagvero.USBCellLink";
        static readonly Guid PropertySet=new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3");
        [StructLayout(LayoutKind.Sequential)] struct PropertyKey {
            public Guid Format; public uint Id;
            public PropertyKey(uint id){Format=PropertySet;Id=id;}
        }
        [StructLayout(LayoutKind.Sequential)] struct CountedArray { public uint Count; public IntPtr Pointer; }
        // CountedArray supplies the native union size: 16 bytes on x86, 24 on x64.
        [StructLayout(LayoutKind.Explicit)] struct PropVariant {
            [FieldOffset(0)] public ushort Type;
            [FieldOffset(8)] public IntPtr Pointer;
            [FieldOffset(8)] public CountedArray Array;
        }
        [ComImport,Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"),InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        interface IPropertyStore {
            [PreserveSig] int GetCount(out uint count);
            [PreserveSig] int GetAt(uint index,out PropertyKey key);
            [PreserveSig] int GetValue(ref PropertyKey key,out PropVariant value);
            [PreserveSig] int SetValue(ref PropertyKey key,ref PropVariant value);
            [PreserveSig] int Commit();
        }
        [DllImport("shell32.dll",CharSet=CharSet.Unicode)] static extern int SetCurrentProcessExplicitAppUserModelID(string id);
        [DllImport("shell32.dll")] static extern int SHGetPropertyStoreForWindow(IntPtr window,ref Guid iid,[MarshalAs(UnmanagedType.Interface)]out IPropertyStore store);
        [DllImport("ole32.dll")] static extern int PropVariantClear(ref PropVariant value);
        static void Set(IPropertyStore store,uint id,string text){
            PropertyKey key=new PropertyKey(id);
            PropVariant value=new PropVariant();value.Type=31;value.Pointer=Marshal.StringToCoTaskMemUni(text);
            try{Marshal.ThrowExceptionForHR(store.SetValue(ref key,ref value));}
            finally{PropVariantClear(ref value);}
        }
        static string Get(IPropertyStore store,uint id){
            PropertyKey key=new PropertyKey(id);PropVariant value;
            Marshal.ThrowExceptionForHR(store.GetValue(ref key,out value));
            try{
                if(value.Type==0)return null;
                if(value.Type!=31&&value.Type!=8)throw new InvalidOperationException("Unexpected shell property type.");
                return Marshal.PtrToStringUni(value.Pointer);
            }finally{PropVariantClear(ref value);}
        }
        static IPropertyStore WindowStore(IntPtr window){
            if(window==IntPtr.Zero)throw new ArgumentException("A window handle is required.");
            Guid iid=typeof(IPropertyStore).GUID;IPropertyStore store;
            Marshal.ThrowExceptionForHR(SHGetPropertyStoreForWindow(window,ref iid,out store));return store;
        }
        public static void SetProcessIdentity(){Marshal.ThrowExceptionForHR(SetCurrentProcessExplicitAppUserModelID(AppId));}
        public static void SetWindowIdentity(IntPtr window,string launcherPath){
            if(String.IsNullOrEmpty(launcherPath)||!Path.IsPathRooted(launcherPath))throw new ArgumentException("An absolute launcher path is required.");
            string path=Path.GetFullPath(launcherPath);IPropertyStore store=WindowStore(window);
            try{
                Set(store,2,"\""+path+"\"");Set(store,3,path+",0");Set(store,4,"Sagvero USB Cell Link");
                Set(store,5,AppId); // Identity comes last, after relaunch properties.
            }finally{Marshal.ReleaseComObject(store);}
        }
        public static string GetWindowAppId(IntPtr window){IPropertyStore store=WindowStore(window);try{return Get(store,5);}finally{Marshal.ReleaseComObject(store);}}
        public static string GetWindowRelaunchCommand(IntPtr window){IPropertyStore store=WindowStore(window);try{return Get(store,2);}finally{Marshal.ReleaseComObject(store);}}
        public static string GetWindowIconResource(IntPtr window){IPropertyStore store=WindowStore(window);try{return Get(store,3);}finally{Marshal.ReleaseComObject(store);}}
        static object LoadShortcut(string path,int mode){
            object link=Activator.CreateInstance(Type.GetTypeFromCLSID(new Guid("00021401-0000-0000-C000-000000000046")));
            try{((IPersistFile)link).Load(Path.GetFullPath(path),mode);return link;}catch{Marshal.ReleaseComObject(link);throw;}
        }
        public static void SetShortcutIdentity(string path){
            object link=LoadShortcut(path,2);
            try{IPropertyStore store=(IPropertyStore)link;Set(store,5,AppId);Marshal.ThrowExceptionForHR(store.Commit());((IPersistFile)link).Save(Path.GetFullPath(path),true);}
            finally{Marshal.ReleaseComObject(link);}
        }
        public static string GetShortcutAppId(string path){object link=LoadShortcut(path,0);try{return Get((IPropertyStore)link,5);}finally{Marshal.ReleaseComObject(link);}}
    }
}
