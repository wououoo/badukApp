"""KataGo 소스 최소 수정(빌드 전에 한 번, 여러 번 돌려도 같음). 사용: python patch_katago.py <KataGo 소스 폴더>
1) openclhelpers.cpp: Qualcomm Adreno 는 clGetDeviceIDs 에 CPU|GPU|ACCELERATOR 를 묶어 주면
   CL_INVALID_DEVICE_TYPE 을 낸다(S23 12-13 실측) -> 그 오류면 GPU, ALL, DEFAULT 순서로 다시 묻고 결과를 로그에 남긴다."""
import sys

p = sys.argv[1] + "/cpp/neuralnet/openclhelpers.cpp"
s = open(p, encoding="utf-8", newline="").read()
if "[baduk ffi v2]" in s:
    print("이미 고침"); sys.exit(0)
nl = "\r\n" if "\r\n" in s else "\n"
old = ("      deviceIds.data() + numDevicesTotal, &numDevices);" + nl +
       "    //Allow there to be 0 devices on this platform, just move on to the next")
assert s.count(old) == 1, "고칠 자리를 못 찾음(KataGo 판이 바뀜?)"
new = nl.join([
    "      deviceIds.data() + numDevicesTotal, &numDevices);",
    "    //[baduk ffi v2] Qualcomm Adreno: 종류를 OR 로 묶으면 CL_INVALID_DEVICE_TYPE -> GPU, ALL, DEFAULT 순서로 다시 묻는다",
    "    if(err == CL_INVALID_DEVICE_TYPE) {",
    "      const cl_device_type kinds[3] = {CL_DEVICE_TYPE_GPU, CL_DEVICE_TYPE_ALL, CL_DEVICE_TYPE_DEFAULT};",
    "      const char* kindNames[3] = {\"GPU\", \"ALL\", \"DEFAULT\"};",
    "      for(int k = 0; k < 3 && err == CL_INVALID_DEVICE_TYPE; k++) {",
    "        err = clGetDeviceIDs(platformId, kinds[k], (cl_uint)(deviceIds.size() - numDevicesTotal),",
    "          deviceIds.data() + numDevicesTotal, &numDevices);",
    "        if(logger != NULL)",
    "          logger->write(string(\"[baduk ffi] clGetDeviceIDs \") + kindNames[k] + \" err=\" + Global::intToString((int)err) + \" n=\" + Global::intToString(err == CL_SUCCESS ? (int)numDevices : 0));",
    "      }",
    "    }",
    "    //Allow there to be 0 devices on this platform, just move on to the next"])
open(p, "w", encoding="utf-8", newline="").write(s.replace(old, new))
print("고침:", p)
