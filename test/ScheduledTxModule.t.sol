// SPDX-License-Identifier: LGPL-3.0-only
pragma solidity ^0.8.13;

import {Test, console} from "forge-std/Test.sol";
import {ScheduledTxModule} from "../src/ScheduledTxModule.sol";
import {TestSafeBase} from "./utils/TestSafeBase.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {Safe} from "safe-smart-account/Safe.sol";
import {SignMessageLib} from "safe-smart-account/libraries/SignMessageLib.sol";
import {Enum} from "safe-smart-account/common/Enum.sol";

contract ScheduledTxModuleTest is TestSafeBase {
    // Written out here rather than read from the module, so a wrong type string in the module fails the tests.
    bytes32 constant PERMIT_TYPEHASH = keccak256(
        "ScheduledTxModule(address safe,address to,uint256 value,bytes data,uint256 nonce,uint64 executeAfter,uint64 deadline)"
    );

    ScheduledTxModule scheduledTxModule;
    SafeInstance instance;
    ERC20 token;
    SignMessageLib signMessageLib;

    event Cancelled(address indexed safe, uint256 indexed nonce);
    event Executed(address indexed safe, uint256 indexed nonce);

    function setUp() public {
        scheduledTxModule = new ScheduledTxModule();
        signMessageLib = new SignMessageLib();
        (, uint256 key) = makeAddrAndKey("alice");
        uint256[] memory ownerPKs = new uint256[](1);
        ownerPKs[0] = key;
        instance = _setupSafe(ownerPKs, 1, 0);
        enableModule(instance, address(scheduledTxModule));

        MockERC20 mockToken = new MockERC20("MockToken", "MTK");
        mockToken.mint(address(instance.safe), 1000 ether);
        token = ERC20(mockToken);
        vm.deal(address(instance.safe), 1000 ether);
    }

    function getDomainSeparator() internal view returns (bytes32) {
        return keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256(bytes("ScheduledTxModule")),
                keccak256(bytes("1")),
                block.chainid,
                address(scheduledTxModule)
            )
        );
    }

    // Standard EIP-712 pre-image of a scheduled transaction: dynamic `bytes` are hashed, as the spec requires.
    function encodeScheduledTx(
        address safe,
        address to,
        uint256 value,
        bytes memory data,
        uint256 nonce,
        uint64 executeAfter,
        uint64 deadline
    )
        internal
        view
        returns (bytes memory)
    {
        bytes32 structHash =
            keccak256(abi.encode(PERMIT_TYPEHASH, safe, to, value, keccak256(data), nonce, executeAfter, deadline));
        return abi.encodePacked("\x19\x01", getDomainSeparator(), structHash);
    }

    function signScheduledTx(
        uint256 pk,
        address safe,
        address to,
        uint256 value,
        bytes memory data,
        uint256 nonce,
        uint64 executeAfter,
        uint64 deadline
    )
        internal
        view
        returns (bytes memory)
    {
        bytes32 digest = keccak256(encodeScheduledTx(safe, to, value, data, nonce, executeAfter, deadline));
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, digest);
        return abi.encodePacked(r, s, v);
    }

    function test_Transfer() public {
        address receiver = makeAddr("bob");
        bool result = execTransaction(instance, receiver, 0.5 ether, "");
        assertTrue(result);
        assertEq(receiver.balance, 0.5 ether);
    }

    function test_ERC20Transfer() public {
        address to = makeAddr("bob");
        uint256 amount = 1 ether;
        bytes memory data = abi.encodeWithSignature("transfer(address,uint256)", to, amount);
        uint64 executeAfter = uint64(block.timestamp);
        uint64 deadline = uint64(block.timestamp + 1 days);

        uint256 beforeBalanceBob = token.balanceOf(to);
        uint256 beforeBalanceSafe = token.balanceOf(address(instance.safe));

        bytes memory signature = signScheduledTx(
            instance.ownerPKs[0], address(instance.safe), address(token), 0, data, 0, executeAfter, deadline
        );

        // Execute the scheduled transaction
        scheduledTxModule.execute(address(instance.safe), address(token), 0, data, 0, executeAfter, deadline, signature);

        // Verify balances
        assertEq(token.balanceOf(to) - beforeBalanceBob, amount);
        assertEq(beforeBalanceSafe - token.balanceOf(address(instance.safe)), amount);
    }

    function test_ExecuteTransaction() public {
        address to = makeAddr("bob");
        uint256 value = 1 ether;
        uint64 executeAfter = uint64(block.timestamp);
        uint64 deadline = uint64(block.timestamp + 1 days);

        uint256 beforeBalanceBob = to.balance;
        uint256 beforeBalanceSafe = address(instance.safe).balance;

        bytes memory signature =
            signScheduledTx(instance.ownerPKs[0], address(instance.safe), to, value, "", 0, executeAfter, deadline);

        // Execute the scheduled transaction
        scheduledTxModule.execute(address(instance.safe), to, value, "", 0, executeAfter, deadline, signature);

        // Verify balances
        assertEq(to.balance - beforeBalanceBob, value);
        assertEq(beforeBalanceSafe - address(instance.safe).balance, value);
    }

    function test_ExecuteEmitsEvent() public {
        address to = makeAddr("bob");
        uint64 executeAfter = uint64(block.timestamp);
        uint64 deadline = uint64(block.timestamp + 1 days);
        uint256 nonce = 3;

        bytes memory signature = signScheduledTx(
            instance.ownerPKs[0], address(instance.safe), to, 1 ether, "", nonce, executeAfter, deadline
        );

        vm.expectEmit(true, true, false, false, address(scheduledTxModule));
        emit Executed(address(instance.safe), nonce);

        scheduledTxModule.execute(address(instance.safe), to, 1 ether, "", nonce, executeAfter, deadline, signature);
    }

    // A signature produced by a wallet via eth_signTypedData_v4 (hashed here by Foundry's EIP-712 implementation,
    // independently of this test's own helper) must verify.
    function test_ExecuteWithWalletTypedDataSignature() public {
        address to = address(token);
        bytes memory data = abi.encodeWithSignature("transfer(address,uint256)", makeAddr("bob"), 1 ether);
        uint64 executeAfter = uint64(block.timestamp);
        uint64 deadline = uint64(block.timestamp + 1 days);
        uint256 nonce = 9;

        string memory typedData = string.concat(
            '{"types":{"EIP712Domain":[{"name":"name","type":"string"},{"name":"version","type":"string"},',
            '{"name":"chainId","type":"uint256"},{"name":"verifyingContract","type":"address"}],',
            '"ScheduledTxModule":[{"name":"safe","type":"address"},{"name":"to","type":"address"},',
            '{"name":"value","type":"uint256"},{"name":"data","type":"bytes"},{"name":"nonce","type":"uint256"},',
            '{"name":"executeAfter","type":"uint64"},{"name":"deadline","type":"uint64"}]},',
            '"primaryType":"ScheduledTxModule","domain":{"name":"ScheduledTxModule","version":"1","chainId":',
            vm.toString(block.chainid),
            ',"verifyingContract":"',
            vm.toString(address(scheduledTxModule)),
            '"},"message":{"safe":"',
            vm.toString(address(instance.safe)),
            '","to":"',
            vm.toString(to),
            '","value":"0","data":"',
            vm.toString(data),
            '","nonce":"',
            vm.toString(nonce),
            '","executeAfter":"',
            vm.toString(uint256(executeAfter)),
            '","deadline":"',
            vm.toString(uint256(deadline)),
            '"}}'
        );
        bytes32 digest = vm.eip712HashTypedData(typedData);
        assertEq(
            digest,
            scheduledTxModule.getScheduledTxHash(address(instance.safe), to, 0, data, nonce, executeAfter, deadline)
        );

        (uint8 v, bytes32 r, bytes32 s) = vm.sign(instance.ownerPKs[0], digest);
        scheduledTxModule.execute(
            address(instance.safe), to, 0, data, nonce, executeAfter, deadline, abi.encodePacked(r, s, v)
        );

        assertEq(token.balanceOf(makeAddr("bob")), 1 ether);
    }

    // Fixed inputs -> expected hashes, shared with the backend and wallet test suites (see README).
    // Expected values were computed with ethers v6 `TypedDataEncoder`.
    function test_HashTestVector() public {
        vm.chainId(11155111);
        address module = 0x4444444444444444444444444444444444444444;
        deployCodeTo("ScheduledTxModule.sol:ScheduledTxModule", module);

        bytes32 hash = ScheduledTxModule(module)
            .getScheduledTxHash(
                0x1111111111111111111111111111111111111111,
                0x2222222222222222222222222222222222222222,
                1 ether,
                hex"a9059cbb000000000000000000000000333333333333333333333333333333333333333300000000000000000000000000000000000000000000000000000000000003e8",
                42,
                1767225600,
                1767312000
            );

        assertEq(
            ScheduledTxModule(module).PERMIT_TYPEHASH(),
            0xd8832b118a9a7ad1d5c4b83794a6222f4a14df97f19a6babc49f22ba732c8ae0
        );
        assertEq(
            ScheduledTxModule(module).getDomainSeparator(),
            0xf6bc74ff95903cf7cba741b72631731c62d7ccde525666ac31d597b406b3bdae
        );
        assertEq(hash, 0xdbaa41a3dccfe01f609e6ad38e1dd95521389df8cc62f0a5c2c2677f4df16599);
    }

    function test_GetScheduledTxHash() public view {
        address to = address(0xB0B);
        bytes memory data = hex"deadbeef";

        assertEq(scheduledTxModule.getDomainSeparator(), getDomainSeparator());
        assertEq(
            scheduledTxModule.getScheduledTxHash(address(instance.safe), to, 1, data, 2, 3, 4),
            keccak256(encodeScheduledTx(address(instance.safe), to, 1, data, 2, 3, 4))
        );
    }

    function test_RevertIfCalledEarly() public {
        address to = makeAddr("bob");
        uint256 value = 1 ether;
        uint64 executeAfter = uint64(block.timestamp + 1 hours);
        uint64 deadline = uint64(block.timestamp + 1 days);

        bytes memory signature =
            signScheduledTx(instance.ownerPKs[0], address(instance.safe), to, value, "", 0, executeAfter, deadline);

        vm.expectRevert(ScheduledTxModule.TooEarly.selector);
        scheduledTxModule.execute(address(instance.safe), to, value, "", 0, executeAfter, deadline, signature);
    }

    function test_RevertIfCalledAfterDeadline() public {
        address to = makeAddr("bob");
        uint256 value = 1 ether;
        uint64 executeAfter = uint64(block.timestamp);
        uint64 deadline = uint64(block.timestamp + 1 hours);

        bytes memory signature =
            signScheduledTx(instance.ownerPKs[0], address(instance.safe), to, value, "", 0, executeAfter, deadline);

        vm.warp(block.timestamp + 2 hours);

        vm.expectRevert(ScheduledTxModule.TransactionExpired.selector);
        scheduledTxModule.execute(address(instance.safe), to, value, "", 0, executeAfter, deadline, signature);
    }

    function test_RevertIfAlreadyExecuted() public {
        address to = makeAddr("bob");
        uint256 value = 1 ether;
        uint64 executeAfter = uint64(block.timestamp);
        uint64 deadline = uint64(block.timestamp + 1 days);
        uint256 nonce = 0;

        bytes memory signature =
            signScheduledTx(instance.ownerPKs[0], address(instance.safe), to, value, "", nonce, executeAfter, deadline);

        scheduledTxModule.execute(address(instance.safe), to, value, "", nonce, executeAfter, deadline, signature);

        vm.expectRevert(ScheduledTxModule.AlreadyExecuted.selector);
        scheduledTxModule.execute(address(instance.safe), to, value, "", nonce, executeAfter, deadline, signature);
    }

    function test_RevertWhenSignaturesAreInvalid() public {
        address to = makeAddr("bob");
        uint256 value = 1 ether;
        uint64 executeAfter = uint64(block.timestamp);
        uint64 deadline = uint64(block.timestamp + 1 days);

        (, uint256 wrongKey) = makeAddrAndKey("eve");
        bytes memory signature =
            signScheduledTx(wrongKey, address(instance.safe), to, value, "", 0, executeAfter, deadline);

        vm.expectRevert(bytes("GS026"));
        scheduledTxModule.execute(address(instance.safe), to, value, "", 0, executeAfter, deadline, signature);
    }

    // The permit commits to the calldata: executing different data with the same signature fails.
    function test_RevertIfDataDiffersFromSigned() public {
        bytes memory signedData = abi.encodeWithSignature("transfer(address,uint256)", makeAddr("bob"), 1 ether);
        bytes memory otherData = abi.encodeWithSignature("transfer(address,uint256)", makeAddr("eve"), 1 ether);
        uint64 executeAfter = uint64(block.timestamp);
        uint64 deadline = uint64(block.timestamp + 1 days);

        bytes memory signature = signScheduledTx(
            instance.ownerPKs[0], address(instance.safe), address(token), 0, signedData, 0, executeAfter, deadline
        );

        vm.expectRevert(bytes("GS026"));
        scheduledTxModule.execute(
            address(instance.safe), address(token), 0, otherData, 0, executeAfter, deadline, signature
        );
    }

    function test_ModuleTxFailureReverts() public {
        address to = makeAddr("bob");
        uint256 value = 1000000 ether;
        uint64 executeAfter = uint64(block.timestamp);
        uint64 deadline = uint64(block.timestamp + 1 days);

        bytes memory signature =
            signScheduledTx(instance.ownerPKs[0], address(instance.safe), to, value, "", 0, executeAfter, deadline);

        vm.expectRevert(ScheduledTxModule.ModuleTxFailed.selector);
        scheduledTxModule.execute(address(instance.safe), to, value, "", 0, executeAfter, deadline, signature);
    }

    // Both Safes are owned by alice alone, so the second Safe would accept her signature. The permit must still
    // be rejected there because it names the first Safe.
    function test_CannotReplayOnAnotherSafeWithSameOwner() public {
        SafeInstance memory instance2 = _setupSafe(instance.ownerPKs, 1, 1);
        enableModule(instance2, address(scheduledTxModule));
        vm.deal(address(instance2.safe), 1000 ether);

        address to = makeAddr("charlie");
        uint256 value = 1 ether;
        uint64 executeAfter = uint64(block.timestamp);
        uint64 deadline = uint64(block.timestamp + 1 days);

        bytes memory signature =
            signScheduledTx(instance.ownerPKs[0], address(instance.safe), to, value, "", 0, executeAfter, deadline);

        scheduledTxModule.execute(address(instance.safe), to, value, "", 0, executeAfter, deadline, signature);

        // Anyone can see the signature once it has been executed; replaying it on the second Safe must fail
        vm.prank(makeAddr("attacker"));
        vm.expectRevert(bytes("GS026"));
        scheduledTxModule.execute(address(instance2.safe), to, value, "", 0, executeAfter, deadline, signature);

        assertEq(address(instance2.safe).balance, 1000 ether);
        assertFalse(scheduledTxModule.nonces(address(instance2.safe), 0));
    }

    // Safe X is 2-of-2 {alice, bob} and Safe Y is 2-of-3 {alice, bob, carol}: the signatures on a permit for X
    // also meet Y's threshold, so only the Safe address in the permit keeps it from executing on Y.
    function test_CannotReplayOnAnotherSafeWithOverlappingOwners() public {
        (, uint256 aliceKey) = makeAddrAndKey("alice");
        (, uint256 bobKey) = makeAddrAndKey("bob");
        (, uint256 carolKey) = makeAddrAndKey("carol");
        // Keys are listed in ascending owner address order (bob < alice < carol), as Safe requires for signatures
        uint256[] memory xPKs = new uint256[](2);
        xPKs[0] = bobKey;
        xPKs[1] = aliceKey;
        uint256[] memory yPKs = new uint256[](3);
        yPKs[0] = bobKey;
        yPKs[1] = aliceKey;
        yPKs[2] = carolKey;
        SafeInstance memory safeX = _setupSafe(xPKs, 2, 10);
        SafeInstance memory safeY = _setupSafe(yPKs, 2, 11);
        enableModule(safeX, address(scheduledTxModule));
        enableModule(safeY, address(scheduledTxModule));
        vm.deal(address(safeX.safe), 10 ether);
        vm.deal(address(safeY.safe), 10 ether);

        address to = makeAddr("dave");
        uint64 executeAfter = uint64(block.timestamp);
        uint64 deadline = uint64(block.timestamp + 1 days);
        uint256 nonce = 7;

        bytes memory signatures = bytes.concat(
            signScheduledTx(bobKey, address(safeX.safe), to, 1 ether, "", nonce, executeAfter, deadline),
            signScheduledTx(aliceKey, address(safeX.safe), to, 1 ether, "", nonce, executeAfter, deadline)
        );

        vm.expectRevert(bytes("GS026"));
        scheduledTxModule.execute(address(safeY.safe), to, 1 ether, "", nonce, executeAfter, deadline, signatures);
        assertEq(address(safeY.safe).balance, 10 ether);

        // The same signatures are valid for the Safe they were made for
        scheduledTxModule.execute(address(safeX.safe), to, 1 ether, "", nonce, executeAfter, deadline, signatures);
        assertEq(to.balance, 1 ether);
    }

    function test_RevertIfModuleDisabled() public {
        address to = makeAddr("bob");
        uint256 value = 1 ether;
        uint64 executeAfter = uint64(block.timestamp);
        uint64 deadline = uint64(block.timestamp + 1 days);

        bytes memory signature =
            signScheduledTx(instance.ownerPKs[0], address(instance.safe), to, value, "", 0, executeAfter, deadline);

        bytes memory disableModuleData =
            abi.encodeWithSignature("disableModule(address,address)", address(0x1), address(scheduledTxModule));
        execTransaction(instance, address(instance.safe), 0, disableModuleData);

        vm.expectRevert(bytes("GS104"));
        scheduledTxModule.execute(address(instance.safe), to, value, "", 0, executeAfter, deadline, signature);
    }

    function test_RevertIfSafeConfigurationChanges() public {
        address to = makeAddr("bob");
        uint64 executeAfter = uint64(block.timestamp);
        uint64 deadline = uint64(block.timestamp + 1 days);

        bytes memory signature =
            signScheduledTx(instance.ownerPKs[0], address(instance.safe), to, 1 ether, "", 0, executeAfter, deadline);

        (, uint256 newOwnerKey) = makeAddrAndKey("newOwner");
        bytes memory swapOwnerData = abi.encodeWithSignature(
            "swapOwner(address,address,address)", address(0x1), vm.addr(instance.ownerPKs[0]), vm.addr(newOwnerKey)
        );
        execTransaction(instance, address(instance.safe), 0, swapOwnerData);

        vm.expectRevert(bytes("GS026"));
        scheduledTxModule.execute(address(instance.safe), to, 1 ether, "", 0, executeAfter, deadline, signature);
    }

    function test_CancelPreventsExecution() public {
        address to = makeAddr("bob");
        uint256 value = 1 ether;
        uint64 executeAfter = uint64(block.timestamp);
        uint64 deadline = uint64(block.timestamp + 1 days);
        uint256 nonce = 0;

        bytes memory signature =
            signScheduledTx(instance.ownerPKs[0], address(instance.safe), to, value, "", nonce, executeAfter, deadline);

        // Safe cancels the scheduled transaction
        bytes memory cancelData = abi.encodeWithSelector(ScheduledTxModule.cancel.selector, nonce);
        execTransaction(instance, address(scheduledTxModule), 0, cancelData);

        assertTrue(scheduledTxModule.cancelled(address(instance.safe), nonce));

        vm.expectRevert(ScheduledTxModule.TransactionCancelled.selector);
        scheduledTxModule.execute(address(instance.safe), to, value, "", nonce, executeAfter, deadline, signature);
    }

    function test_CancelEmitsEvent() public {
        uint256 nonce = 5;
        bytes memory cancelData = abi.encodeWithSelector(ScheduledTxModule.cancel.selector, nonce);

        vm.expectEmit(true, true, false, false, address(scheduledTxModule));
        emit Cancelled(address(instance.safe), nonce);

        execTransaction(instance, address(scheduledTxModule), 0, cancelData);
    }

    function test_CancelBeforeAnyExecution() public {
        address to = makeAddr("bob");
        uint256 value = 1 ether;
        uint64 executeAfter = uint64(block.timestamp);
        uint64 deadline = uint64(block.timestamp + 1 days);
        uint256 nonce = 0;

        // Cancel a nonce for which no permit has ever been signed
        bytes memory cancelData = abi.encodeWithSelector(ScheduledTxModule.cancel.selector, nonce);
        execTransaction(instance, address(scheduledTxModule), 0, cancelData);

        // A freshly signed permit on that same nonce is still un-executable
        bytes memory signature =
            signScheduledTx(instance.ownerPKs[0], address(instance.safe), to, value, "", nonce, executeAfter, deadline);

        vm.expectRevert(ScheduledTxModule.TransactionCancelled.selector);
        scheduledTxModule.execute(address(instance.safe), to, value, "", nonce, executeAfter, deadline, signature);
    }

    function test_CannotCancelAnotherSafesNonce() public {
        (, uint256 bobKey) = makeAddrAndKey("bob");
        uint256[] memory bobPKs = new uint256[](1);
        bobPKs[0] = bobKey;
        SafeInstance memory instance2 = _setupSafe(bobPKs, 1, 1);
        enableModule(instance2, address(scheduledTxModule));
        vm.deal(address(instance2.safe), 1000 ether);

        address to = makeAddr("charlie");
        uint256 value = 1 ether;
        uint64 executeAfter = uint64(block.timestamp);
        uint64 deadline = uint64(block.timestamp + 1 days);
        uint256 nonce = 0;

        // instance cancels its own nonce 0
        bytes memory cancelData = abi.encodeWithSelector(ScheduledTxModule.cancel.selector, nonce);
        execTransaction(instance, address(scheduledTxModule), 0, cancelData);

        // instance2's nonce 0 is unaffected: a valid permit still executes
        bytes memory signature = signScheduledTx(
            instance2.ownerPKs[0], address(instance2.safe), to, value, "", nonce, executeAfter, deadline
        );

        uint256 beforeBalance = to.balance;
        scheduledTxModule.execute(address(instance2.safe), to, value, "", nonce, executeAfter, deadline, signature);

        assertFalse(scheduledTxModule.cancelled(address(instance2.safe), nonce));
        assertEq(to.balance - beforeBalance, value);
    }

    function test_CanStillExecuteUncancelledNonce() public {
        address to = makeAddr("bob");
        uint256 value = 1 ether;
        uint64 executeAfter = uint64(block.timestamp);
        uint64 deadline = uint64(block.timestamp + 1 days);

        // Cancel nonce 0
        bytes memory cancelData = abi.encodeWithSelector(ScheduledTxModule.cancel.selector, uint256(0));
        execTransaction(instance, address(scheduledTxModule), 0, cancelData);

        // Nonce 1 is untouched and executes normally
        uint256 nonce = 1;
        bytes memory signature =
            signScheduledTx(instance.ownerPKs[0], address(instance.safe), to, value, "", nonce, executeAfter, deadline);

        uint256 beforeBalance = to.balance;
        scheduledTxModule.execute(address(instance.safe), to, value, "", nonce, executeAfter, deadline, signature);

        assertEq(to.balance - beforeBalance, value);
    }

    function test_CannotCancelAlreadyExecutedNonce() public {
        address to = makeAddr("bob");
        uint256 value = 1 ether;
        uint64 executeAfter = uint64(block.timestamp);
        uint64 deadline = uint64(block.timestamp + 1 days);
        uint256 nonce = 0;

        bytes memory signature =
            signScheduledTx(instance.ownerPKs[0], address(instance.safe), to, value, "", nonce, executeAfter, deadline);

        scheduledTxModule.execute(address(instance.safe), to, value, "", nonce, executeAfter, deadline, signature);

        // Cancelling an already-executed nonce reverts and never marks it cancelled.
        // Prank as the Safe so cancel's msg.sender check applies to the executed nonce.
        vm.prank(address(instance.safe));
        vm.expectRevert(ScheduledTxModule.AlreadyExecuted.selector);
        scheduledTxModule.cancel(nonce);

        assertFalse(scheduledTxModule.cancelled(address(instance.safe), nonce));
    }

    function test_ExecuteWithEIP1271ContractOwner() public {
        // Setup a parent Safe owned by alice (an EOA), so it can produce EIP-1271 signatures.
        address[] memory parentOwners = new address[](1);
        parentOwners[0] = vm.addr(instance.ownerPKs[0]);
        bytes memory initData = abi.encodeWithSelector(
            Safe.setup.selector,
            parentOwners,
            uint256(1),
            address(0),
            "",
            address(handler),
            address(0),
            uint256(0),
            address(0)
        );
        Safe parentSafe = Safe(payable(address(proxyFactory.createProxyWithNonce(address(singleton), initData, 42))));

        // Make parentSafe the owner of the main Safe instance (replacing alice, the EOA owner).
        // 0x1 is the sentinel node that precedes the first owner in the linked list.
        bytes memory swapOwnerData = abi.encodeWithSignature(
            "swapOwner(address,address,address)", address(0x1), vm.addr(instance.ownerPKs[0]), address(parentSafe)
        );
        execTransaction(instance, address(instance.safe), 0, swapOwnerData);

        // Module is already enabled on instance in setUp().

        address to = makeAddr("bob");
        uint256 value = 1 ether;
        uint64 executeAfter = uint64(block.timestamp);
        uint64 deadline = uint64(block.timestamp + 1 days);
        uint256 nonce = 0;

        // Sign the scheduled transaction from parentSafe: pre-approve the permit pre-image so
        // parentSafe's EIP-1271 validation passes when the module calls checkSignatures.
        bytes memory preimage = encodeScheduledTx(address(instance.safe), to, value, "", nonce, executeAfter, deadline);
        signMessageOnParent(parentSafe, preimage);
        bytes memory contractSig = contractSignature(address(parentSafe));

        // Execute the scheduled transaction on the main Safe instance.
        uint256 beforeBalance = to.balance;
        scheduledTxModule.execute(address(instance.safe), to, value, "", nonce, executeAfter, deadline, contractSig);

        assertEq(to.balance - beforeBalance, value);
        assertTrue(scheduledTxModule.nonces(address(instance.safe), nonce));
    }

    // Marks `preimage` as signed on `parentSafe` via SignMessageLib (delegatecall), signed by alice.
    function signMessageOnParent(Safe parentSafe, bytes memory preimage) internal {
        bytes memory signData = abi.encodeWithSelector(SignMessageLib.signMessage.selector, preimage);
        uint256 parentNonce = parentSafe.nonce();
        bytes32 txHash = parentSafe.getTransactionHash(
            address(signMessageLib),
            0,
            signData,
            Enum.Operation.DelegateCall,
            0,
            0,
            0,
            address(0),
            address(0),
            parentNonce
        );
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(instance.ownerPKs[0], txHash);
        parentSafe.execTransaction(
            address(signMessageLib),
            0,
            signData,
            Enum.Operation.DelegateCall,
            0,
            0,
            0,
            address(0),
            payable(address(0)),
            abi.encodePacked(r, s, v)
        );
    }

    // Safe contract signature (v == 0) pointing at `owner`, with an empty inner signature
    // (relies on a pre-approved message).
    function contractSignature(address owner) internal pure returns (bytes memory) {
        bytes32 r = bytes32(uint256(uint160(owner)));
        bytes32 s = bytes32(uint256(65));
        uint8 v = 0;
        return abi.encodePacked(r, s, v, uint256(0));
    }
}
