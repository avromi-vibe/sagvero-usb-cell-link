using System;
using System.IO;
using System.Numerics;
using System.Security.Cryptography;
using System.Text;

namespace UsbCellLink {
    public interface IDebugIdentity { byte[] Sign(byte[] token); byte[] PublicKey(); }
    public sealed class DebugIdentity : IDebugIdentity, IDisposable {
        readonly RSACryptoServiceProvider rsa;
        public DebugIdentity(string file) {
            rsa=new RSACryptoServiceProvider(2048); rsa.PersistKeyInCsp=false;
            if(string.IsNullOrEmpty(file)) return; // PowerShell binds $null to an empty string.
            if(File.Exists(file)) {
                byte[] clear=ProtectedData.Unprotect(File.ReadAllBytes(file),null,DataProtectionScope.CurrentUser);
                try { rsa.FromXmlString(Encoding.UTF8.GetString(clear)); }
                finally { Array.Clear(clear,0,clear.Length); }
            } else {
                file=Path.GetFullPath(file);
                Directory.CreateDirectory(Path.GetDirectoryName(file));
                byte[] clear=Encoding.UTF8.GetBytes(rsa.ToXmlString(true));
                try {
                    byte[] encrypted=ProtectedData.Protect(clear,null,DataProtectionScope.CurrentUser);
                    using(FileStream output=new FileStream(file,FileMode.CreateNew,FileAccess.Write,FileShare.None))
                        output.Write(encrypted,0,encrypted.Length);
                } finally { Array.Clear(clear,0,clear.Length); }
            }
        }
        public byte[] Sign(byte[] token) {
            if(token.Length!=20) throw new IOException("Invalid USB authorization token.");
            return rsa.SignHash(token,CryptoConfig.MapNameToOID("SHA1"));
        }
        public byte[] PublicKey() {
            RSAParameters key=rsa.ExportParameters(false);
            if(key.Modulus.Length!=256) throw new IOException("A 2048-bit USB identity is required.");
            byte[] modulus=(byte[])key.Modulus.Clone(); Array.Reverse(modulus);
            byte[] unsigned=new byte[257]; Buffer.BlockCopy(modulus,0,unsigned,0,256);
            BigInteger n=new BigInteger(unsigned);
            byte[] rr=BigInteger.ModPow(new BigInteger(2),4096,n).ToByteArray();
            uint low=BitConverter.ToUInt32(modulus,0), inverse=1;
            unchecked { for(int i=0;i<5;i++) inverse*=2-low*inverse; inverse=0-inverse; }
            uint exponent=0; foreach(byte b in key.Exponent) exponent=(exponent<<8)|b;
            byte[] packed=new byte[524];
            Buffer.BlockCopy(BitConverter.GetBytes(64),0,packed,0,4);
            Buffer.BlockCopy(BitConverter.GetBytes(inverse),0,packed,4,4);
            Buffer.BlockCopy(modulus,0,packed,8,256);
            Buffer.BlockCopy(rr,0,packed,264,Math.Min(rr.Length,256));
            Buffer.BlockCopy(BitConverter.GetBytes(exponent),0,packed,520,4);
            return Encoding.ASCII.GetBytes(Convert.ToBase64String(packed)+" USBCellLink@Windows\0");
        }
        public bool VerifyForTest(byte[] token,byte[] signature) { return rsa.VerifyHash(token,CryptoConfig.MapNameToOID("SHA1"),signature); }
        public void Dispose() { rsa.Dispose(); }
    }
}
