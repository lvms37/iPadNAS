# iPadNAS (MVP 1단계)

아이패드 내부 저장소를 활용해 **구글 드라이브처럼 여러 기기에서 실시간 접속**하는 개인 NAS 앱입니다.  
Windows에서 코드를 작성하고 **GitHub Actions(macOS Runner)**로 `.ipa`를 자동 빌드한 뒤, **Sideloadly / AltStore / SideStore**로 아이패드에 설치하는 흐름에 맞춰 구성되어 있습니다.

## 주요 기능 (MVP 1단계)
- **순수 Swift `Network.framework` HTTP 서버** (외부 Swift 패키지 의존성 없음)
- **Bonjour(mDNS) 자동 광고**: `_http._tcp` (`iPadNAS.local:8080`)
- **HTTP Range 스트리밍**: 동영상·오디오 탐색(seek) 지원
- **단일 관리자 인증**: Keychain 저장(Salt + 반복 SHA-256 해시), HttpOnly 세션 쿠키, 연속 로그인 실패 차단
- **파일/폴더 관리 & 휴지통**: 목록 조회, 검색, 폴더 생성, 드래그&드롭 업로드(요청당 최대 512MB), 이름 변경, 이동, 소프트 삭제/복원/영구 삭제
- **내장 웹 UI**: PC·모바일 브라우저에서 로그인, 그리드/리스트 전환, 이미지/영상/오디오/PDF/텍스트 미리보기
- **iPad 대기 대시보드**: 서버 시작/중지, LAN/Bonjour 주소 복사, 저장공간·배터리 상태, **저휘도 대기 모드(화면 항상 켜짐)**

## 프로젝트 구조
```text
iPadNAS/
├── .github/workflows/build-ipa.yml   # macOS 러너 자동 .ipa 빌드
├── project.yml                       # XcodeGen 프로젝트 정의
└── iPadNAS/
    ├── iPadNASApp.swift
    ├── Info.plist
    ├── iPadNAS.entitlements
    ├── Core/
    │   ├── AuthManager.swift         # Keychain 비밀번호 + 세션/레이트리밋
    │   ├── HTTPRequest.swift         # HTTP 파서/응답 모델
    │   ├── MimeTypes.swift           # MIME 및 파일 카테고리
    │   ├── NASServer.swift           # NWListener + REST API + Range 스트리밍
    │   ├── NetworkInfo.swift         # Wi-Fi IPv4 조회
    │   └── StorageManager.swift      # Documents/NASRoot + .NASTrash
    ├── UI/
    │   ├── ContentView.swift         # 대시보드 & 저휘도 대기 모드
    │   └── ServerViewModel.swift     # 서버/배터리/저장공간 상태 관리
    └── WebUI/
        ├── index.html
        ├── styles.css
        └── app.js
```

## 빌드 & 아이패드 설치 방법 (Windows 환경)
1. 이 폴더를 GitHub 저장소에 push (`main` 브랜치)합니다.
2. GitHub 저장소의 **Actions → Build Unsigned iPadOS IPA** 실행 완료 후 `iPadNAS-unsigned-ipa` 아티팩트(`iPadNAS.ipa`)를 다운로드합니다.
3. Windows에서 **Sideloadly** 또는 **AltStore / SideStore**를 열고 `iPadNAS.ipa`를 본인 Apple ID로 서명해 아이패드에 설치합니다.
   - 무료 Apple ID: 7일마다 갱신 필요 (`SideStore`/`AltStore` 자동 갱신 권장)
   - 유료 Apple Developer (\$99/년): 1년 유지
4. 아이패드에서 앱을 실행하고 **로컬 네트워크 권한 허용** → **비밀번호 설정**을 완료합니다.

## 외부 접속 설정 (`cloudflared`, 무료)
1. 공유기에서 아이패드의 IP를 **고정 DHCP(IP 예약)**로 고정합니다 (예: `192.168.0.50`).
2. 집에 항상 켜둔 PC/라즈베리파이/공유기에 `cloudflared`를 설치합니다.
3. Cloudflare Dashboard → **Zero Trust → Networks → Tunnels**에서 무료 터널을 만들고, Public Hostname(예: `nas.example.com`)의 Service를 다음과 같이 연결합니다:
   ```text
   http://192.168.0.50:8080
   ```
4. 이제 외부에서 VPN 없이 `https://nas.example.com`으로 접속해 구글 드라이브처럼 사용할 수 있습니다.

## 다음 단계 (MVP 2단계 예정)
- **대용량(수 GB) 스트리밍 파일 업로드**: 메모리 버퍼 대신 디스크 직접 스트리밍 (`FileHandle` / 청크 업로드)
- **WebDAV 지원**: Windows 탐색기 / macOS Finder / iOS 파일 앱 네트워크 드라이브 마운트
- **썸네일 캐시 & 사진/영상 갤러리 전용 뷰**
- **외부 접속 시 Cloudflare Access(이메일 OTP 등) 2차 보안 연동**
