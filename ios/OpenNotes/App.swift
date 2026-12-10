// OpenNotes for iPad: the OpenNotes web app in a native shell, which adds what Safari
// can't give web pages: Apple Pencil Pro squeeze (hold to erase), plus printing and file
// saving that WKWebView doesn't do on its own.
import UIKit
import WebKit

let appURL = URL(string: "https://rocketpuppet.github.io/opennotes/")!

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        window = UIWindow(frame: UIScreen.main.bounds)
        window?.rootViewController = NotesViewController()
        window?.makeKeyAndVisible()
        return true
    }
}

final class NotesViewController: UIViewController, UIPencilInteractionDelegate, WKNavigationDelegate,
                                 WKDownloadDelegate, WKScriptMessageHandler {
    private var webView: WKWebView!
    private var downloadURL: URL?

    override func loadView() {
        let config = WKWebViewConfiguration()
        config.limitsNavigationsToAppBoundDomains = true // lets the service worker run, so notes open offline
        config.userContentController.add(self, name: "print")
        webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.scrollView.contentInsetAdjustmentBehavior = .never // the page handles safe areas itself

        let root = UIView()
        root.backgroundColor = UIColor(red: 0.93, green: 0.94, blue: 0.96, alpha: 1)
        webView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: root.topAnchor),
            webView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        ])
        let pencil = UIPencilInteraction()
        pencil.delegate = self
        root.addInteraction(pencil)
        view = root
        webView.load(URLRequest(url: appURL))
    }

    // Apple Pencil Pro squeeze: the page switches to the eraser on "began" and back to the
    // previous tool on "ended".
    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction,
                           didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        let phase: String
        switch squeeze.phase {
        case .began: phase = "began"
        case .ended, .cancelled: phase = "ended"
        default: return
        }
        webView.evaluateJavaScript("window.opennotesSqueeze && window.opennotesSqueeze('\(phase)')")
    }

    // Export PDF: the page posts the notebook name; print it with iOS's print sheet.
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        let info = UIPrintInfo(dictionary: nil)
        info.jobName = message.body as? String ?? "OpenNotes"
        info.outputType = .general
        let printer = UIPrintInteractionController.shared
        printer.printInfo = info
        printer.printFormatter = webView.viewPrintFormatter()
        printer.present(from: CGRect(x: view.bounds.midX, y: 60, width: 1, height: 1), in: view, animated: true)
    }

    // Backup: the page "downloads" a file; save it to a temp file, then let the user pick where it goes.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 preferences: WKWebpagePreferences,
                 decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        decisionHandler(navigationAction.shouldPerformDownload ? .download : .allow, preferences)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(suggestedFilename)
        try? FileManager.default.removeItem(at: url)
        downloadURL = url
        completionHandler(url)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let url = downloadURL else { return }
        present(UIDocumentPickerViewController(forExporting: [url], asCopy: true), animated: true)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        let alert = UIAlertController(title: "Backup failed", message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}
