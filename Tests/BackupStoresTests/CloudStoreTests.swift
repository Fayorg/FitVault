import Foundation
import Testing
@testable import BackupStores

@Suite("S3 and cloud accounts")
struct CloudStoreTests {
    static let start = Date(timeIntervalSince1970: 1_790_000_000)

    func s3(_ transfer: FakeTransfer, bucket: String = "health", secret: String = "secret/key+1") throws -> S3Store {
        try S3Store(endpoint: "https://s3.example.com", region: "eu-1", bucket: bucket, prefix: "my backups/", accessKey: "AKID", secretKey: secret, transfer: transfer)
    }

    func session(_ provider: OAuthProvider, _ transfer: FakeTransfer, expiresIn: TimeInterval = 3600) throws -> (OAuthSession, MemorySecretStore) {
        let tokens = OAuthTokens(refreshToken: "refresh-1", accessToken: "access-1", expiresAt: Self.start.addingTimeInterval(expiresIn))
        let secrets = MemorySecretStore(["place": try tokens.encoded])
        return (OAuthSession(provider: provider, account: "place", secrets: secrets, transfer: transfer, clock: { Self.start }), secrets)
    }

    @Test("Signatures match the examples in the AWS documentation")
    func signatures() throws {
        let signer = S3Signer(accessKey: "AKIAIOSFODNN7EXAMPLE", secretKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", region: "us-east-1")
        let date = try #require(HTTPDate.iso("2013-05-24T00:00:00Z"))
        let host = "examplebucket.s3.amazonaws.com"
        let get = signer.headers(method: "GET", host: host, path: "/test.txt", query: [], headers: ["Range": "bytes=0-9"], payloadHash: S3Signer.emptyHash, date: date)
        #expect(get["Authorization"] == "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request,SignedHeaders=host;range;x-amz-content-sha256;x-amz-date,Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41")
        let put = signer.headers(
            method: "PUT",
            host: host,
            path: "/test%24file.text",
            query: [],
            headers: ["Date": "Fri, 24 May 2013 00:00:00 GMT", "x-amz-storage-class": "REDUCED_REDUNDANCY"],
            payloadHash: "44ce7dd67c959e0d3524ffac1771dfbba87d2b6b4b4e99e42034a8b803f8b072",
            date: date
        )
        #expect(put["Authorization"]?.hasSuffix("Signature=98ad721746da40c64f1a55b78f14c238d841ea1380cd77a1b5971af0ece108bd") == true)
        let list = signer.headers(method: "GET", host: host, path: "/", query: [("prefix", "J"), ("max-keys", "2")], headers: [:], payloadHash: S3Signer.emptyHash, date: date)
        #expect(list["Authorization"]?.hasSuffix("Signature=34b48302e7b5fa45bde8084f4b7868a86f0a534bc59db6670ed5711ef69dc6f7") == true)
    }

    @Test("S3 keeps the store contract, across pages")
    func s3Contract() async throws {
        let cloud = FakeS3(bucket: "health", accessKey: "AKID", secretKey: "secret/key+1", region: "eu-1")
        let store = try s3(FakeTransfer(cloud))
        try await checkContract(store)
        for index in 0..<5 {
            try await store.write(Data("\(index)".utf8), to: "many/\(index)")
        }
        #expect(try await store.list("many").map(\.name) == ["0", "1", "2", "3", "4"])
        #expect(cloud.objects.current.keys.allSatisfy { $0.hasPrefix("my backups/") })
    }

    @Test("S3 errors say what to do, and busy answers are tried again")
    func s3Errors() async throws {
        let transfer = FakeTransfer(FakeS3(bucket: "health", accessKey: "AKID", secretKey: "secret/key+1", region: "eu-1"))
        await #expect(throws: BackupStoreError.signIn("The key ID or the secret key wasn't accepted.")) {
            _ = try await s3(transfer, secret: "wrong").list("")
        }
        await #expect(throws: BackupStoreError.refused("There is no bucket called other there.")) {
            _ = try await s3(transfer, bucket: "other").list("")
        }
        transfer.failures.update { $0 = [HTTPReply(status: 503, headers: ["retry-after": "0"])] }
        #expect(try await s3(transfer).list("").isEmpty)
        transfer.failures.update { $0 = Array(repeating: HTTPReply(status: 503, headers: ["retry-after": "0"]), count: 3) }
        await #expect(throws: BackupStoreError.unreachable("The storage is busy (error 503).")) {
            _ = try await s3(transfer).list("")
        }
    }

    @Test("Google Drive keeps the store contract")
    func googleDrive() async throws {
        let cloud = FakeGoogleDrive()
        let transfer = FakeTransfer(cloud)
        let (session, _) = try session(.google(clientID: "id", clientSecret: "s"), transfer)
        try await checkContract(GoogleDriveStore(session: session))
        #expect(cloud.files.current.values.filter { $0.name == "FitVault" }.count == 1)
    }

    @Test("OneDrive keeps the store contract, in parts")
    func oneDrive() async throws {
        let transfer = FakeTransfer(FakeOneDrive())
        let (session, _) = try session(.microsoft(clientID: "id"), transfer)
        try await checkContract(OneDriveStore(session: session, transfer: transfer, chunk: 70_000))
    }

    @Test("Dropbox keeps the store contract, in parts")
    func dropbox() async throws {
        let transfer = FakeTransfer(FakeDropbox())
        let (session, _) = try session(.dropbox(clientID: "id"), transfer)
        try await checkContract(DropboxStore(session: session, chunk: 70_000))
        try await checkContract(DropboxStore(session: session, chunk: 1_000_000))
    }

    @Test("Access is renewed when it expires or is rejected, and the new sign-in is kept")
    func refresh() async throws {
        let cloud = FakeDropbox()
        let transfer = FakeTransfer(cloud)
        let (expired, secrets) = try session(.dropbox(clientID: "id"), transfer, expiresIn: 30)
        _ = try await DropboxStore(session: expired).list("")
        #expect(cloud.tokens.forms.current.map { $0["refresh_token"] } == ["refresh-1"])
        let saved = try JSONDecoder().decode(OAuthTokens.self, from: Data(#require(try secrets.read("place")).utf8))
        #expect(saved.refreshToken == cloud.tokens.refresh.current)
        cloud.tokens.access.update { $0 = "changed" }
        _ = try await DropboxStore(session: expired).list("")
        #expect(cloud.tokens.forms.current.count == 2)
        cloud.tokens.ended.update { $0 = true }
        cloud.tokens.access.update { $0 = "changed again" }
        await #expect(throws: BackupStoreError.signIn("Your Dropbox sign-in has ended. Sign in again.")) {
            _ = try await DropboxStore(session: expired).list("")
        }
    }

    @Test("Browser sign-in checks the state and proves itself with PKCE")
    func signIn() async throws {
        let cloud = FakeOneDrive()
        let transfer = FakeTransfer(cloud)
        let opened = Box<URL?>(nil)
        let tokens = try await OAuthSignIn(provider: .microsoft(clientID: "id-1"), transfer: transfer).run(timeout: 10) { url in
            opened.update { $0 = url }
            let query = queryItems(URLRequest(url: url))
            let redirect = try #require(query["redirect_uri"]).replacingOccurrences(of: "localhost", with: "127.0.0.1")
            let state = try #require(query["state"])
            Task.detached {
                _ = try? await URLSession.shared.data(from: URL(string: redirect + "/?code=stolen&state=wrong")!)
                _ = try? await URLSession.shared.data(from: URL(string: redirect + "/?code=good&state=" + state)!)
            }
        }
        #expect(tokens.refreshToken == cloud.tokens.refresh.current)
        let form = try #require(cloud.tokens.forms.current.first)
        #expect(form["code"] == "good")
        #expect(form["client_id"] == "id-1")
        #expect(form["client_secret"] == nil)
        let query = queryItems(URLRequest(url: try #require(opened.current)))
        #expect(query["code_challenge"] == OAuthRequests.challenge(try #require(form["code_verifier"])))
        #expect(query["redirect_uri"] == form["redirect_uri"])
        #expect(query["scope"] == "Files.ReadWrite.AppFolder offline_access")
        await #expect(throws: BackupStoreError.self) {
            _ = try await OAuthSignIn(provider: .microsoft(clientID: "")).run { _ in }
        }
    }

    @Test("PKCE matches the example in RFC 7636")
    func pkce() {
        #expect(OAuthRequests.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    @Test("Dropbox arguments only use plain characters")
    func dropboxArgument() throws {
        #expect(try DropboxStore.argument(["path": "/é😀"]) == "{\"path\":\"/\\u00e9\\ud83d\\ude00\"}")
    }
}
