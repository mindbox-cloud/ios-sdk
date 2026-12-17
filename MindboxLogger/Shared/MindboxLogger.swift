//
//  MindboxLogger.swift
//  MindboxLogger
//
//  Created by Akylbek Utekeshev on 01.02.2023.
//  Copyright © 2023 Mikhail Barilov. All rights reserved.
//

import Foundation

public class Logger {
    private typealias Borders = (start: String, end: String)

    private static let subsystem: String = "cloud.Mindbox"
    private static func log(message: String,
                            level: LogLevel,
                            category: LogCategory,
                            borders: Borders,
                            subsystem: String? = nil) {
        MBLogger.shared.log(
            level: level,
            message: borders.start + message + borders.end,
            date: Date(),
            category: category,
            subsystem: subsystem ?? self.subsystem
        )
    }

    public static func error(_ error: LoggerErrorModel,
                             level: LogLevel = .error,
                             category: LogCategory = .network,
                             fileName: String = #file,
                             line: Int = #line,
                             funcName: String = #function) {
        var logMessage: String = ""
        logMessage += "\n[\(error.errorType.rawValue) error: \(error.description ?? "No description")]"
        if let status = error.status {
            logMessage += "\n[status: \(status)]"
        }

        if let statusCode = error.statusCode {
            logMessage += "\n[httpStatusCode: \(statusCode)]"
        }

        if logMessage.isEmpty { return }

        let message = "LogManager: \n--- Error --- \(String(describing: logMessage)) \n--- End ---\n"

        let borders: Borders = ("", "\n")
        log(message: message, level: .debug, category: .network, borders: borders)
    }

    @available(*, deprecated, message: "Method deprecated. Use error(_ error: LoggerErrorModel:) instead")
    public static func error(_ error: MindboxError,
                             level: LogLevel = .error,
                             category: LogCategory = .network,
                             fileName: String = #file,
                             line: Int = #line,
                             funcName: String = #function
    ) {
        var logMessage: String = ""

        switch error {
        case .validationError:
            logMessage += "\n[validationError: \(error.errorDescription ?? "No description")]"
        case let .protocolError(e):
            logMessage += "\n[status: \(e.status)]"
            logMessage += "\n[responseError: \(error.errorDescription ?? "No description")]"
            logMessage += "\n[httpStatusCode: \(e.httpStatusCode)]"
        case let .serverError(e):
            logMessage += "\n\(e.description)"
        case let .internalError(e):
            logMessage += "\n[key: \(e.errorKey)]"
            if let rawError = e.rawError {
                logMessage += "\n[message: \(rawError.localizedDescription)]"
            }
        case let .invalidResponse(e):
            guard let e = e else { return }
            logMessage += "\n[response: \(String(describing: e))]"
        case .connectionError:
            logMessage += "\n[connectionError]"
        case let .unknown(e):
            logMessage += "\n[error: \(e.localizedDescription)]"
        }

        if logMessage.isEmpty { return }

        let message = "LogManager: \n--- Error --- \(String(describing: logMessage)) \n--- End ---\n"

        let borders: Borders = ("", "\n")
        log(message: message, level: .debug, category: .network, borders: borders)
    }

    public static func network(request: URLRequest,
                               httpAdditionalHeaders: [AnyHashable: Any]? = nil,
                               fileName: String = #file,
                               line: Int = #line,
                               funcName: String = #function) {

        let urlString = request.url?.absoluteString ?? ""
        let components = NSURLComponents(string: urlString)

        let method = "\(request.httpMethod ?? "")"
        let path = "\(components?.path ?? "")"
        let query = "\(components?.query ?? "")"
        let host = "\(components?.host ?? "")"

        var requestLog = ""
        requestLog += "[Url]: \(urlString)"
        requestLog += "[Method]: \(method) \(path)?\(query) HTTP/1.1\n"
        requestLog += "[Host]: \(host)\n"

        requestLog += "\n"
        requestLog += "[Headers]: \n"
        httpAdditionalHeaders?.forEach {
            requestLog += "\($0.key): \($0.value)\n"
        }
        for (key, value) in request.allHTTPHeaderFields ?? [:] {
            requestLog += "\(key): \(value)\n"
        }

        if let body = request.httpBody {
            requestLog += "\n[Body]: \n"
            let bodyString = NSString(data: body, encoding: String.Encoding.utf8.rawValue) ?? "Can't render body; not utf8 encoded"
            requestLog += "\n\(bodyString)\n"
        }

        let message = requestLog
        let borders: Borders = ("\n[---------- OUT ---------->\n", "\n------------------------>]")
        log(message: message, level: .debug, category: .network, borders: borders)
    }

    public static func response(data: Data?,
                                response: URLResponse?,
                                error: Error?,
                                fileName: String = #file,
                                line: Int = #line,
                                funcName: String = #function) {
        let urlString = response?.url?.absoluteString
        let components = NSURLComponents(string: urlString ?? "")

        let path = "\(components?.path ?? "")"
        let query = "\(components?.query ?? "")"

        var responseLog = ""
        if let urlString = urlString {
            responseLog += "[Url]: \(urlString)\n"
        }

        if let statusCode = (response as? HTTPURLResponse)?.statusCode {
            responseLog += "[Status code]: HTTP \(statusCode) \(path)?\(query)\n"
        }
        if let host = components?.host {
            responseLog += "[Host]: \(host)\n"
        }

        if let body = data,
           let object = try? JSONSerialization.jsonObject(with: body, options: []),
           let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted]),
           let prettyPrintedString = NSString(data: data, encoding: String.Encoding.utf8.rawValue) {
            responseLog += "[Body]: \n\(prettyPrintedString)\n"
        }

        var level: LogLevel = .debug
        if let error = error {
            responseLog += "\n[Error]: \(error.localizedDescription)\n"
            level = .error
        }
        let message = responseLog
        let borders: Borders = ("\n[<---------- IN ----------\n", "\n<------------------------]")
        log(message: message, level: level, category: .network, borders: borders)
    }

    public static func common(message: String,
                              level: LogLevel = .debug,
                              category: LogCategory = .general,
                              subsystem: String? = nil,
                              fileName: String = #file,
                              line: Int = #line,
                              funcName: String = #function) {
        let borders: Borders = ("", "\n")
        log(message: message, level: level, category: category, borders: borders, subsystem: subsystem)
    }
}
