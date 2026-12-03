import SwiftUI

struct SidebarView: View {
    @Environment(PullRequestStore.self) private var store
    @Binding var selection: PRSection?
    @SceneStorage("ReviewRequestedExpanded") private var reviewRequestedExpanded = true

    var body: some View {
        List(selection: $selection) {
            ForEach(PRSection.topLevel) { section in
                if section == .reviewRequested(nil) {
                    DisclosureGroup(isExpanded: $reviewRequestedExpanded) {
                        ForEach(ReviewTier.allCases, id: \.self) { tier in
                            row(.reviewRequested(tier))
                        }
                    } label: {
                        row(section)
                    }
                } else {
                    row(section)
                }
            }
        }
        .navigationSplitViewColumnWidth(min: 160, ideal: 180)
        .safeAreaInset(edge: .bottom) {
            StatusFooter()
        }
    }

    private func row(_ section: PRSection) -> some View {
        Label(section.title, systemImage: section.systemImage)
            .badge(unreadCount(for: section))
            .tag(section)
    }

    private func unreadCount(for section: PRSection) -> Int {
        switch section {
        case .reviewRequested(nil): store.unreadCount(in: store.visibleReviewRequested)
        case .reviewRequested(let tier?): store.unreadCount(in: store.visibleReviewRequested.filter { ReviewTier($0) == tier })
        case .mine: store.unreadCount(in: store.visibleMine)
        case .inReview, .archived: 0
        }
    }
}

private struct RateLimitLabel: View {
    let name: String
    let rateLimit: RateLimit?

    var body: some View {
        if let rateLimit {
            Text("\(name): 残り \(rateLimit.remaining) / \(rateLimit.limit)")
                .monospacedDigit()
                .foregroundStyle(rateLimit.remaining * 10 < rateLimit.limit ? .orange : .secondary)
                .help("リセット: \(rateLimit.reset.formatted(date: .omitted, time: .shortened))")
        }
    }
}

private struct StatusFooter: View {
    @Environment(PullRequestStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let error = store.lastError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                    .lineLimit(3)
            } else if store.isLoading {
                ProgressView().controlSize(.small)
            } else if let updated = store.lastUpdated {
                Text("更新: \(updated, style: .time)")
                    .foregroundStyle(.secondary)
            }
            RateLimitLabel(name: "REST", rateLimit: store.restRateLimit)
            RateLimitLabel(name: "GraphQL", rateLimit: store.graphQLRateLimit)
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
    }
}
