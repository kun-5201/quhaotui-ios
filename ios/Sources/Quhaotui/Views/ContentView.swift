import SwiftUI

/// 根视图：未登录显示登录页；已登录显示首页（代理账号落地统计页）。
struct ContentView: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        ZStack {
            if appState.auth.isLoggedIn {
                NavigationStack(path: $appState.navPath) {
                    Group {
                        if appState.agentLanding {
                            StatisticsView()
                        } else {
                            HomeView()
                        }
                    }
                    .navigationDestination(for: AppRoute.self) { route in
                        switch route {
                        case .recharge:
                            RechargeView()
                        case .record:
                            RecordView()
                        case .withdraw(let mode):
                            WithdrawView(mode: mode)
                        case .invite:
                            InviteView()
                        case .problem:
                            ProblemListView()
                        case .problemDetail(let problem):
                            ProblemDetailView(problem: problem)
                        case .withdrawAccounts:
                            WithdrawAccountsView()
                        case .placementCreate:
                            PlacementView(mode: .create)
                        case .placementEdit(let task):
                            PlacementView(mode: .edit(task))
                        case .placementRepeat(let task):
                            PlacementView(mode: .repeatTask(task))
                        case .taskDetail(let task):
                            TaskDetailView(task: task)
                        case .paySuccess(let payId):
                            PaySuccessView(payId: payId)
                        case .statistics:
                            StatisticsView()
                        case .editPassword:
                            EditPasswordView()
                        case .bindPassword:
                            BindPasswordView()
                        }
                    }
                }
            } else {
                LoginView()
            }
        }
        .overlay(ToastOverlay())
    }
}
