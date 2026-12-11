//===----------------------------------------------------------------------===//
//
// This source file is part of the RediStack open source project
//
// Copyright (c) 2020 RediStack project authors
// Licensed under Apache License v2.0
//
// See LICENSE.txt for license information
// See CONTRIBUTORS.txt for the list of RediStack project authors
//
// SPDX-License-Identifier: Apache-2.0
//
//===----------------------------------------------------------------------===//


import NIO
@testable import RediStack
import XCTest

final class TLSSetupTests: XCTestCase {
    func test_serverName_isLeftOutForIPAddresses() {
        XCTAssertNil(RedisConnection.tlsServerName(for: "127.0.0.1"))
        XCTAssertNil(RedisConnection.tlsServerName(for: "::1"))
        XCTAssertNil(RedisConnection.tlsServerName(for: "fe80::1%en0"))
        XCTAssertNil(RedisConnection.tlsServerName(for: nil))
        XCTAssertEqual(RedisConnection.tlsServerName(for: "cache.example.com"), "cache.example.com")
        XCTAssertEqual(RedisConnection.tlsServerName(for: "localhost"), "localhost")
    }

    /// An IP address used to make the TLS handler throw, and the connection
    /// then went on in plain text.
    func test_tlsHandler_isMadeForAnIPAddress() throws {
        let address = try SocketAddress.makeAddressResolvingHost("127.0.0.1", port: 6379)
        let config = try RedisConnection.Configuration(address: address, sslMode: true)
        XCTAssertNoThrow(try RedisConnection.makeTLSHandler(for: config))
    }

    /// When TLS cannot be set up, the connection fails rather than going on
    /// without it.
    func test_connection_failsWhenTLSCannotBeSetUp() throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        defer { XCTAssertNoThrow(try group.syncShutdownGracefully()) }
        let server = try ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .bind(host: "127.0.0.1", port: 0)
            .wait()
        defer { XCTAssertNoThrow(try server.close().wait()) }

        let config = try RedisConnection.Configuration(
            address: server.localAddress!,
            sslMode: true,
            sslClientCertificate: Array("not a certificate".utf8)
        )
        XCTAssertThrowsError(try RedisConnection.make(configuration: config, boundEventLoop: group.next()).wait())
    }

    /// A server that never answers the TLS handshake, such as Redis without
    /// TLS, makes the connection fail in time instead of hanging.
    func test_connection_failsWhenTheHandshakeIsNeverAnswered() throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        defer { XCTAssertNoThrow(try group.syncShutdownGracefully()) }
        let server = try ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .bind(host: "127.0.0.1", port: 0)
            .wait()
        defer { XCTAssertNoThrow(try server.close().wait()) }

        var config = try RedisConnection.Configuration(address: server.localAddress!, sslMode: true)
        config.tlsHandshakeTimeout = .milliseconds(200)
        XCTAssertThrowsError(try RedisConnection.make(configuration: config, boundEventLoop: group.next()).wait()) {
            XCTAssertEqual($0 as? RedisClientError, .tlsHandshakeTimedOut)
        }
    }

    /// A server that answers the TLS greeting with something else fails at once.
    func test_connection_failsWhenTheServerDoesNotSpeakTLS() throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        defer { XCTAssertNoThrow(try group.syncShutdownGracefully()) }
        let server = try ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { $0.pipeline.addHandler(PlainReply()) }
            .bind(host: "127.0.0.1", port: 0)
            .wait()
        defer { XCTAssertNoThrow(try server.close().wait()) }

        var config = try RedisConnection.Configuration(address: server.localAddress!, sslMode: true)
        config.tlsHandshakeTimeout = .seconds(5)
        XCTAssertThrowsError(try RedisConnection.make(configuration: config, boundEventLoop: group.next()).wait()) {
            XCTAssertNotEqual($0 as? RedisClientError, .tlsHandshakeTimedOut)
        }
    }
}

/// Answers whatever it is sent with a plain Redis error, as a server without TLS would.
private final class PlainReply: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        context.writeAndFlush(wrapOutboundOut(context.channel.allocator.buffer(string: "-ERR unknown command\r\n")), promise: nil)
    }
}
