import Foundation

public enum CueSources {
    public struct ActiveSlide: Equatable, Sendable {
        public let presentation: String
        public let index: Int
        public let presentationID: UUID?

        public init(presentation: String, index: Int, presentationID: UUID? = nil) {
            self.presentation = presentation
            self.index = index
            self.presentationID = presentationID
        }
    }

    private struct SlideResponse: Decodable {
        struct Slide: Decodable {
            struct Presentation: Decodable {
                let name: String
                let uuid: String?
            }
            let index: Int
            let presentation_id: Presentation
        }
        let presentation_index: Slide?
        let presentation: Slide?
    }

    private struct PlanPage: Decodable {
        struct Item: Decodable {
            struct Attributes: Decodable {
                let title: String
                let sequence: Int
                let item_type: String
            }
            let id: String
            let attributes: Attributes
        }
        let data: [Item]
        let links: [String: String?]?
    }

    public enum SourceError: LocalizedError {
        case address, plan, response(Int)
        public var errorDescription: String? {
            switch self {
            case .address: "Enter the ProPresenter address and port."
            case .plan: "Enter numeric Planning Center service type and plan IDs."
            case .response(let code): "The service returned HTTP \(code)."
            }
        }
    }

    public static func decodeSlide(_ data: Data) throws -> ActiveSlide? {
        // ProPresenter 7's API answers {"presentation_index": {...}}; accept the older
        // {"presentation": {...}} shape too.
        let response = try JSONDecoder().decode(SlideResponse.self, from: data)
        guard let slide = response.presentation_index ?? response.presentation,
              slide.index >= 0 else { return nil }
        return ActiveSlide(presentation: slide.presentation_id.name, index: slide.index,
                           presentationID: slide.presentation_id.uuid.flatMap(UUID.init(uuidString:)))
    }

    public static func proPresenterURL(address: String) throws -> URL {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasScheme = address.contains("://")
        guard var parts = URLComponents(string: hasScheme ? address : "http://" + address),
              ["http", "https"].contains(parts.scheme ?? ""), parts.host?.isEmpty == false,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.port.map({ (1...65535).contains($0) }) ?? true,
              parts.path.isEmpty || parts.path == "/" else { throw SourceError.address }
        if !hasScheme && parts.port == nil { parts.port = 1025 }
        parts.path = "/v1/presentation/slide_index"
        guard let url = parts.url else { throw SourceError.address }
        return url
    }

    public static func activeSlide(address: String, session: URLSession = .shared) async throws -> ActiveSlide? {
        let url = try proPresenterURL(address: address)
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3)
        return try decodeSlide(await fetch(request, session: session))
    }

    public static func planningItems(serviceType: String, plan: String, applicationID: String,
                                     secret: String, session: URLSession = .shared) async throws -> [ServiceCue] {
        guard let typeID = Int(serviceType), typeID > 0, let planID = Int(plan), planID > 0 else {
            throw SourceError.plan
        }
        let auth = Data("\(applicationID):\(secret)".utf8).base64EncodedString()
        let base = "https://api.planningcenteronline.com/services/v2/service_types/\(typeID)/plans/\(planID)/items"
        var items: [PlanPage.Item] = []
        for page in 0..<20 {
            let url = URL(string: "\(base)?per_page=100&offset=\(page * 100)")!
            var request = URLRequest(url: url, timeoutInterval: 10)
            request.setValue("Basic " + auth, forHTTPHeaderField: "Authorization")
            let result = try JSONDecoder().decode(PlanPage.self, from: await fetch(request, session: session))
            items.append(contentsOf: result.data)
            if result.data.isEmpty || (result.links?["next"] ?? nil) == nil { break }
        }
        return items.filter { $0.attributes.item_type != "header" }.sorted { $0.attributes.sequence < $1.attributes.sequence }
            .map { item in
                ServiceCue(title: item.attributes.title, mode: item.attributes.item_type == "song" ? .worship : nil,
                           planningItemID: "\(typeID)/\(planID)/\(item.id)")
            }
    }

    private static func fetch(_ request: URLRequest, session: URLSession = .shared) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw SourceError.response(code) }
        return data
    }
}
