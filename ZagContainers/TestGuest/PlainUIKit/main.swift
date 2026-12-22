import UIKit

// A conventional UIKit app with no Zag code or Zag Info.plist keys: app and
// scene delegates, a navigation stack, a bundled resource, UserDefaults and a
// Documents file. Used to test the runtime with an ordinary app lifecycle.
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        UserDefaults.standard.set(UserDefaults.standard.integer(forKey: "launches") + 1, forKey: "launches")
        return true
    }
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: nil, sessionRole: session.role)
        config.delegateClass = SceneDelegate.self
        return config
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UINavigationController(rootViewController: StatusController())
        window.makeKeyAndVisible()
        self.window = window
    }
    func sceneDidEnterBackground(_ scene: UIScene) { UserDefaults.standard.set(Date(), forKey: "lastBackground") }
}

final class StatusController: UITableViewController {
    private var rows: [(String, String)] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Plain UIKit Test"
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "Detail", style: .plain, target: self, action: #selector(push))
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let file = docs.appendingPathComponent("journal.txt")
        let previous = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        let lines = previous.split(separator: "\n").count + 1
        try? (previous + ISO8601DateFormatter().string(from: Date()) + "\n").write(to: file, atomically: true, encoding: .utf8)
        let resource = Bundle.main.url(forResource: "PlainResource", withExtension: "txt")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }?.trimmingCharacters(in: .whitespacesAndNewlines)
        let background = (UserDefaults.standard.object(forKey: "lastBackground") as? Date).map { ISO8601DateFormatter().string(from: $0) }
        rows = [("Launches (UserDefaults)", String(UserDefaults.standard.integer(forKey: "launches"))),
                ("Launches (Documents file)", String(lines)),
                ("Bundled resource", resource == "plain-uikit-resource-ok" ? "found" : "MISSING"),
                ("Last background", background ?? "none yet"),
                ("Bundle ID", Bundle.main.bundleIdentifier ?? "?"),
                ("Home", NSHomeDirectory())]
    }
    @objc private func push() {
        let detail = UIViewController(); detail.title = "Detail"; detail.view.backgroundColor = .systemBackground
        navigationController?.pushViewController(detail, animated: true)
    }
    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows.count }
    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.textLabel?.text = rows[indexPath.row].0
        cell.detailTextLabel?.text = rows[indexPath.row].1
        cell.detailTextLabel?.numberOfLines = 0
        return cell
    }
}

UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(AppDelegate.self))
